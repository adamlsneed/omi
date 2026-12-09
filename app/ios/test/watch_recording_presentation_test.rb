# frozen_string_literal: true

require 'json'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

class WatchRecordingPresentationTest < Minitest::Test
  IOS_ROOT = File.expand_path('..', __dir__)
  WATCH_ROOT = File.join(IOS_ROOT, 'omiWatchApp')
  PRESENTATION_SOURCE = File.join(WATCH_ROOT, 'RecordingPresentation.swift')
  RECORDER_CONTRACT_SOURCE = File.join(WATCH_ROOT, 'WatchRecorderControlling.swift')
  VIEW_MODEL_SOURCE = File.join(WATCH_ROOT, 'WatchAudioRecorderViewModel.swift')
  CONTENT_VIEW_SOURCE = File.join(WATCH_ROOT, 'ContentView.swift')
  LOCALIZATION_CATALOG = File.join(WATCH_ROOT, 'Localizable.xcstrings')
  PROJECT_FILE = File.join(IOS_ROOT, 'Runner.xcodeproj', 'project.pbxproj')

  ACCESSIBILITY_KEYS = %w[
    watch.accessibility.elapsedRecordingTime
    watch.accessibility.recordingInProgress
    watch.accessibility.startRecording
    watch.accessibility.stopRecording
  ].freeze

  def test_watch_bundle_declares_why_it_needs_the_microphone
    stdout, stderr, status = Open3.capture3(
      'plutil', '-convert', 'json', '-o', '-', File.join(IOS_ROOT, 'omiWatchApp-Info.plist'),
    )
    assert status.success?, "Watch Info.plist must be valid: #{stderr}"
    description = JSON.parse(stdout)['NSMicrophoneUsageDescription']
    assert_kind_of String, description, 'watchOS terminates microphone access without a usage description'
    refute_empty description.strip
  end

  def test_actual_presentation_controller_removes_the_ripple_after_five_seconds
    Dir.mktmpdir('watch-recording-presentation') do |directory|
      harness = File.join(directory, 'main.swift')
      binary = File.join(directory, 'watch-recording-presentation-test')
      File.write(harness, <<~SWIFT)
        import Foundation

        @MainActor
        final class ControlledSleeper {
            private(set) var requestedDuration: TimeInterval?
            private var continuation: CheckedContinuation<Void, Never>?

            var isWaiting: Bool { continuation != nil }

            func sleep(for duration: TimeInterval) async throws {
                requestedDuration = duration
                await withCheckedContinuation { continuation = $0 }
            }

            func resume() {
                continuation?.resume()
                continuation = nil
            }
        }

        @main
        struct RecordingPresentationTestHarness {
            @MainActor
            static func main() async {
                let startedAt = Date(timeIntervalSinceReferenceDate: 1_000)
                let sleeper = ControlledSleeper()
                let controller = RecordingPresentationController(
                    now: { startedAt },
                    sleep: { duration in try await sleeper.sleep(for: duration) }
                )

                let transition = Task { @MainActor in
                    await controller.update(isRecording: true, startedAt: startedAt)
                }

                while !sleeper.isWaiting {
                    await Task.yield()
                }

                precondition(controller.phase == .animating)
                precondition(controller.phase.showsRecordingRipple)
                precondition(sleeper.requestedDuration == 5)

                sleeper.resume()
                await transition.value

                precondition(controller.phase == .elapsedTimer)
                precondition(!controller.phase.showsRecordingRipple)
                precondition(
                    RecordingPresentation.elapsedTime(
                        startedAt: startedAt,
                        now: startedAt.addingTimeInterval(3_661)
                    ) == 3_661
                )

                let resumedController = RecordingPresentationController(
                    now: { startedAt.addingTimeInterval(6) },
                    sleep: { _ in preconditionFailure("an elapsed recording must not restart the animation") }
                )
                await resumedController.update(isRecording: true, startedAt: startedAt)
                precondition(resumedController.phase == .elapsedTimer)
                precondition(!resumedController.phase.showsRecordingRipple)

                await resumedController.update(isRecording: false, startedAt: nil)
                precondition(resumedController.phase == .idle)
            }
        }
      SWIFT

      compile_and_run(PRESENTATION_SOURCE, harness, binary: binary)
    end
  end

  def test_view_typechecks_against_the_shared_production_recorder_contract
    Dir.mktmpdir('watch-recording-view') do |directory|
      test_recorder = File.join(directory, 'TestWatchRecorder.swift')
      File.write(test_recorder, <<~SWIFT)
        import Combine
        import Foundation

        @MainActor
        final class TestWatchRecorder: WatchRecorderControlling {
            @Published var isRecording = false
            @Published var recordingStartedAt: Date?

            func startRecording() {}
            func stopRecording() {}
        }
      SWIFT

      stdout, stderr, status = Open3.capture3(
        'swiftc',
        '-parse-as-library',
        '-typecheck',
        RECORDER_CONTRACT_SOURCE,
        PRESENTATION_SOURCE,
        test_recorder,
        CONTENT_VIEW_SOURCE,
      )
      assert status.success?, "watch recording view failed to typecheck:\n#{stdout}\n#{stderr}"
    end
  end

  def test_real_view_model_is_bound_to_the_shared_production_contract
    source = File.binread(VIEW_MODEL_SOURCE)

    assert_match(
      /class\s+WatchAudioRecorderViewModel\s*:\s*NSObject\s*,\s*WatchRecorderControlling/,
      source,
      'the real watch recorder must conform to the same compiler-checked contract used by the view',
    )
  end

  def test_each_watch_configuration_declares_a_microphone_purpose
    project, stderr, status = Open3.capture3('plutil', '-convert', 'json', '-o', '-', PROJECT_FILE)
    assert status.success?, "could not read Watch target configurations: #{stderr}"
    objects = JSON.parse(project).fetch('objects')
    target = objects.values.find { |object| object['isa'] == 'PBXNativeTarget' && object['name'] == 'omiWatchApp' }
    refute_nil target, 'the Watch app target must be present'
    configurations = objects.fetch(target.fetch('buildConfigurationList')).fetch('buildConfigurations')
    refute_empty configurations

    configurations.each do |id|
      configuration = objects.fetch(id)
      plist = File.join(IOS_ROOT, configuration.fetch('buildSettings').fetch('INFOPLIST_FILE'))
      purpose, error, result = Open3.capture3(
        'plutil', '-extract', 'NSMicrophoneUsageDescription', 'raw', '-expect', 'string', '-o', '-', plist
      )
      assert result.success? && !purpose.strip.empty?, "#{configuration.fetch('name')} Watch bundle requires a microphone purpose: #{error}"
    end
  end

  def test_accessibility_catalog_covers_every_native_project_locale
    catalog = JSON.parse(File.binread(LOCALIZATION_CATALOG))
    strings = catalog.fetch('strings')
    content_view = File.binread(CONTENT_VIEW_SOURCE)
    native_locales = native_project_locales

    ACCESSIBILITY_KEYS.each do |key|
      assert_includes content_view, %("#{key}")
      localizations = strings.fetch(key).fetch('localizations')

      native_locales.each do |locale|
        value = localizations.fetch(locale).fetch('stringUnit').fetch('value')
        refute_empty value, "#{key} must have a #{locale} translation"
      end
    end
  end

  def test_quick_capture_checkpoints_survive_relaunch_and_duplicate_delivery
    Dir.mktmpdir('watch-capture-store') do |directory|
      harness = File.join(directory, 'main.swift')
      File.write(harness, <<~SWIFT)
        import Foundation
        @main struct CaptureStoreHarness {
          static func main() throws {
            let root = URL(fileURLWithPath: CommandLine.arguments[1])
            let store = WatchCaptureStore(root: root.appendingPathComponent("inbox"))
            let source = root.appendingPathComponent("input.m4a")
            try Data([1, 2, 3, 4]).write(to: source)
            let owner = String(repeating: "a", count: 64)
            let suite = "watch-capture-test-" + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let account = WatchCaptureOwnerCache(defaults: defaults)
            account.receive(owner)
            let offlineRestart = WatchCaptureOwnerCache(defaults: defaults)
            precondition(offlineRestart.owner == owner, "Offline recording must retain its account without a phone handshake")
            account.receive("invalid")
            precondition(account.owner == owner)
            account.receive("")
            precondition(account.owner.isEmpty, "Sign-out must clear future capture admission")
            var recording = WatchCaptureRecord(owner: owner, destination: "idea", createdAt: 1000)
            recording.duration = 4
            try store.receive(source, metadata: recording.wire)
            _ = try store.update(id: recording.id, owner: owner) {
              $0.transcript = "An idea worth keeping"
              $0.conversationId = "conversation-1"
            }
            try store.receive(source, metadata: recording.wire)
            let restarted = WatchCaptureStore(root: store.root)
            var saved = try restarted.records()[0]
            precondition(saved.transcript == "An idea worth keeping")
            precondition(saved.conversationId == "conversation-1")
            precondition(saved.status == "queued")
            var receipt = recording.wire
            receipt["status"] = "saved"
            precondition(!saved.applyReceipt(receipt), "A transport acknowledgment cannot claim a save")
            receipt["resultId"] = "conversation-1"
            receipt["owner"] = String(repeating: "b", count: 64)
            precondition(!saved.applyReceipt(receipt), "A different account cannot acknowledge this recording")
            receipt["owner"] = owner
            precondition(saved.applyReceipt(receipt))
            try restarted.save(saved)
            receipt["status"] = "failed"
            precondition(!saved.applyReceipt(receipt), "Late failures cannot overwrite a saved receipt")
            try restarted.receive(source, metadata: recording.wire)
            let persisted = try restarted.records()[0]
            let audio = try Data(contentsOf: restarted.audioURL(recording.id))
            precondition(persisted.status == "saved")
            precondition(audio == Data([1, 2, 3, 4]))
            do {
              _ = try restarted.audioURL("../../outside")
              preconditionFailure("Path traversal admitted")
            } catch WatchCaptureStoreError.invalidRecord { }
            var foreign = recording.wire
            foreign["owner"] = String(repeating: "b", count: 64)
            do {
              try restarted.receive(source, metadata: foreign)
              preconditionFailure("Conflicting owner admitted")
            } catch WatchCaptureStoreError.conflictingRecord { }
            precondition(WatchCaptureRecord(metadata: ["id": "bad"]) == nil)
            print("ok")
          }
        }
      SWIFT
      binary = File.join(directory, 'capture-store-test')
      source = File.join(IOS_ROOT, 'WatchCapture', 'WatchCaptureStore.swift')
      stdout, stderr, status = Open3.capture3('swiftc', '-parse-as-library', source, harness, '-o', binary)
      assert status.success?, "capture store compile failed:\n#{stdout}\n#{stderr}"
      stdout, stderr, status = Open3.capture3(binary, directory)
      assert status.success?, "capture store assertions failed:\n#{stdout}\n#{stderr}"
      assert_equal "ok\n", stdout
    end
  end

  def test_watch_aac_is_decoded_to_a_measurable_pcm_wav_without_changing_the_original
    Dir.mktmpdir('watch-capture-audio') do |directory|
      harness = File.join(directory, 'main.swift')
      File.write(harness, <<~SWIFT)
        import Foundation
        import AVFoundation
        @main struct CaptureAudioHarness {
          static func main() throws {
            let root = URL(fileURLWithPath: CommandLine.arguments[1])
            let store = WatchCaptureStore(root: root)
            let id = UUID().uuidString
            let original = try store.audioURL(id)
            try autoreleasepool {
              let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32000)!
              buffer.frameLength = 32000
              for frame in 0..<32000 {
                buffer.floatChannelData![0][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 16000)) * 0.25
              }
              let recording = try AVAudioFile(forWriting: original, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000
              ])
              try recording.write(from: buffer)
            }
            let originalBytes = try Data(contentsOf: original)
            let wav = try store.transcriptionAudioURL(id)
            precondition(wav.pathExtension == "wav")
            let decoded = try AVAudioFile(forReading: wav)
            precondition(decoded.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM)
            precondition(decoded.fileFormat.streamDescription.pointee.mBitsPerChannel == 16)
            precondition(decoded.fileFormat.sampleRate == 16000)
            precondition(decoded.fileFormat.channelCount == 1)
            precondition(abs(Double(decoded.length) / 16000 - 2) < 0.1)
            let samples = AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 32000)!
            try decoded.read(into: samples)
            let peak = (0..<Int(samples.frameLength)).map { abs(samples.floatChannelData![0][$0]) }.max()!
            precondition(peak > 0.1, "Conversion must preserve audio, not produce silence")
            let restarted = WatchCaptureStore(root: root)
            let cached = try restarted.transcriptionAudioURL(id)
            precondition(cached == wav)
            let retained = try Data(contentsOf: original)
            precondition(retained == originalBytes, "Original recordings must survive conversion and retry")
            let badID = UUID().uuidString
            try Data([1, 2, 3, 4]).write(to: store.audioURL(badID))
            do {
              _ = try store.transcriptionAudioURL(badID)
              preconditionFailure("Unreadable audio admitted")
            } catch { }
            precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent(badID + ".wav").path))
            print("ok")
          }
        }
      SWIFT
      source = File.join(IOS_ROOT, 'WatchCapture', 'WatchCaptureStore.swift')
      binary = File.join(directory, 'capture-audio-test')
      stdout, stderr, status = Open3.capture3('swiftc', '-parse-as-library', source, harness, '-o', binary)
      assert status.success?, "capture audio compile failed:\n#{stdout}\n#{stderr}"
      stdout, stderr, status = Open3.capture3(binary, directory)
      assert status.success?, "capture audio assertions failed:\n#{stdout}\n#{stderr}"
      assert_equal "ok\n", stdout
    end
  end

  def test_capture_progress_is_ordered_survives_upgrade_and_never_calls_waiting_a_failure
    Dir.mktmpdir('watch-capture-progress') do |directory|
      harness = File.join(directory, 'main.swift')
      File.write(harness, <<~SWIFT)
        import Foundation
        @main struct CaptureProgressHarness {
          static func main() throws {
            let owner = String(repeating: "a", count: 64)
            var record = WatchCaptureRecord(owner: owner, destination: "idea", createdAt: 1000)
            record.status = "queued"
            // Simulate metadata written by the installed version before progress fields existed.
            var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
            old.removeValue(forKey: "processingPhase")
            old.removeValue(forKey: "receiptUpdatedAt")
            record = try JSONDecoder().decode(WatchCaptureRecord.self, from: JSONSerialization.data(withJSONObject: old))
            precondition(record.stage(now: 2000) == .waitingPhone)
            precondition(!record.stage(now: 2000).showsRetry)
            precondition(record.stage(now: 2000, transferFraction: 0) == .waitingPhone)
            precondition(record.stage(now: 2000, transferFraction: 0.25) == .sending)
            var receipt = record.wire
            receipt["processingPhase"] = "transcribing"
            receipt["receiptUpdatedAt"] = "2000"
            precondition(record.applyReceipt(receipt))
            precondition(record.stage(now: 2001) == .transcribing)
            precondition(!record.stage(now: 2001).showsRetry)
            precondition(record.stage(now: 2100) == .waitingProcessing, "Suspension must not leave an endless active spinner")
            receipt["processingPhase"] = "saving"
            receipt["receiptUpdatedAt"] = "2002"
            precondition(record.applyReceipt(receipt))
            precondition(record.stage(now: 2003) == .savingIdea)
            receipt["processingPhase"] = "transcribing"
            receipt["receiptUpdatedAt"] = "2001"
            precondition(!record.applyReceipt(receipt), "Delayed background messages cannot rewind newer progress")
            record.error = "processing"
            precondition(!record.stage(now: 2003).showsRetry)
            record.error = "transport"
            precondition(record.stage(now: 2003) == .retrying)
            precondition(record.stage(now: 2003).showsRetry)
            receipt["status"] = "saved"
            receipt["resultId"] = "idea-1"
            precondition(record.applyReceipt(receipt))
            precondition(record.stage(now: 9000) == .ideaSaved)
            precondition(!record.stage(now: 9000).showsRetry)
            receipt["status"] = "queued"
            receipt["receiptUpdatedAt"] = "9001"
            precondition(!record.applyReceipt(receipt), "Saved confirmations cannot disappear into a stale queue")
            var task = WatchCaptureRecord(owner: owner, destination: "task", createdAt: 1000)
            task.status = "queued"
            task.processingPhase = "saving"
            task.receiptUpdatedAt = 2000
            precondition(task.stage(now: 2001) == .savingTask)
            task.status = "failed"
            task.error = "no_speech"
            precondition(task.stage(now: 2001) == .noSpeech)
            precondition(task.stage(now: 2001).showsRetry)
            print("ok")
          }
        }
      SWIFT
      source = File.join(IOS_ROOT, 'WatchCapture', 'WatchCaptureStore.swift')
      binary = File.join(directory, 'capture-progress-test')
      stdout, stderr, status = Open3.capture3('swiftc', '-parse-as-library', source, harness, '-o', binary)
      assert status.success?, "capture progress compile failed:\n#{stdout}\n#{stderr}"
      stdout, stderr, status = Open3.capture3(binary)
      assert status.success?, "capture progress assertions failed:\n#{stdout}\n#{stderr}"
      assert_equal "ok\n", stdout
    end
  end

  def test_idle_capture_polling_does_not_redecode_saved_history
    Dir.mktmpdir('watch-capture-queue') do |directory|
      binary = File.join(directory, 'capture-queue-test')
      source = File.join(IOS_ROOT, 'WatchCapture', 'WatchCaptureStore.swift')
      harness = File.join(IOS_ROOT, 'test/fixtures/watch_capture_queue_harness.swift')
      stdout, stderr, status = Open3.capture3('swiftc', '-parse-as-library', source, harness, '-o', binary)
      assert status.success?, "capture queue compile failed:\n#{stdout}\n#{stderr}"
      stdout, stderr, status = Open3.capture3(binary, File.join(directory, 'inbox'))
      assert status.success?, "capture queue assertions failed:\n#{stdout}\n#{stderr}"
      assert_includes stdout, 'cached: 20 idle polls, 500 record reads (one cold inventory)'
      assert_includes stdout, 'old host selection: 20 idle polls, 10000 record reads'
      assert_includes stdout, 'ok: intake, retry, owner/time fields, receipt, restart, durability, failure'
    end
  end

  private

  def compile_and_run(*sources, binary:)
    stdout, stderr, compile_status = Open3.capture3(
      'swiftc',
      '-parse-as-library',
      *sources,
      '-o',
      binary,
    )
    assert compile_status.success?, "swiftc failed:\n#{stdout}\n#{stderr}"

    stdout, stderr, run_status = Open3.capture3(binary)
    assert run_status.success?, "timing assertions failed:\n#{stdout}\n#{stderr}"
  end

  def native_project_locales
    project = File.binread(PROJECT_FILE)
    block = project.match(/knownRegions = \((.*?)\);/m)&.captures&.first
    refute_nil block, 'Xcode project must declare knownRegions'

    block.lines.filter_map do |line|
      locale = line.match(/^\s*"?([A-Za-z][A-Za-z0-9_-]*)"?,\s*$/)&.captures&.first
      locale unless locale == 'Base'
    end
  end
end
