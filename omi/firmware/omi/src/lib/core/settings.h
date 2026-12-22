#ifndef SETTINGS_H
#define SETTINGS_H

#include <stdbool.h>
#include <stdint.h>
#include <zephyr/drivers/rtc.h>

/**
 * @brief Initialize the settings subsystem.
 *
 * This loads any persisted settings from flash into memory.
 *
 * @return 0 on success, negative error code otherwise.
 */
int app_settings_init(void);

/**
 * @brief Save the dim light ratio setting.
 *
 * @param new_ratio The new ratio value (e.g., 0-100).
 * @return 0 on success, negative error code otherwise.
 */
int app_settings_save_dim_ratio(uint8_t new_ratio);

/**
 * @brief Get the current dim light ratio.
 *
 * @return The current ratio value.
 */
uint8_t app_settings_get_dim_ratio(void);

/**
 * @brief Save the microphone gain setting.
 *
 * @param new_gain The new gain level (0-8).
 * @return 0 on success, negative error code otherwise.
 */
int app_settings_save_mic_gain(uint8_t new_gain);

/**
 * @brief Get the current microphone gain.
 *
 * @return The current gain level (0-8).
 */
uint8_t app_settings_get_mic_gain(void);

/**
 * @brief Set the runtime recording pause state.
 *
 * This is intentionally not persisted. It reflects a current app-driven mute
 * request and resets to unpaused on reboot.
 *
 * @param paused true to pause recording, false to resume.
 */
void app_settings_set_recording_paused(bool paused);

/**
 * @brief Toggle the runtime recording pause state.
 *
 * This is intentionally not persisted. It is used for immediate firmware-side
 * double-tap feedback before the app confirms the same state over BLE.
 *
 * @return true when recording is now paused, false when recording is now resumed.
 */
bool app_settings_toggle_recording_paused(void);

/**
 * @brief Check whether app-driven recording pause is active.
 *
 * @return true when audio capture should be suppressed.
 */
bool app_settings_is_recording_paused(void);

/**
 * @brief Enable or disable firmware-side double-tap pause feedback.
 *
 * The phone app owns the user's double-tap action setting and syncs this volatile
 * flag after connection or when the setting changes.
 *
 * @param enabled true when double tap should pause/resume recording locally.
 */
void app_settings_set_double_tap_pause_feedback_enabled(bool enabled);

/**
 * @brief Check whether firmware-side double-tap pause feedback is enabled.
 *
 * @return true when a double tap should toggle recording pause before notifying the app.
 */
bool app_settings_is_double_tap_pause_feedback_enabled(void);

/**
 * @brief Set the runtime "idea capture mode" flag.
 *
 * idea-capture: app-driven, not persisted; resets to inactive on reboot.
 * When active, set_led_state() shows a solid green LED with precedence over
 * the normal mute/charging/connected states.
 *
 * @param active true to enter idea capture mode, false to leave it.
 */
void app_settings_set_idea_capture_active(bool active);

/**
 * @brief Toggle the runtime "idea capture mode" flag.
 *
 * @return true when idea capture mode is now active, false when inactive.
 */
bool app_settings_toggle_idea_capture_active(void);

/**
 * @brief Check whether idea capture mode is active.
 *
 * @return true when the pendant is in idea capture mode (solid green LED).
 */
bool app_settings_is_idea_capture_active(void);

/**
 * @brief Save the RTC timestamp setting.
 *
 * @param ts The new RTC timestamp.
 * @return 0 on success, negative error code otherwise.
 */
int app_settings_save_rtc_timestamp(struct rtc_time ts);

/**
 * @brief Get the current RTC timestamp.
 *
 * @return The current RTC timestamp.
 */
struct rtc_time app_settings_get_rtc_timestamp(void);

/**
 * @brief Save the UTC epoch time base (seconds).
 *
 * This is used by the application timekeeping layer to provide a stable
 * increasing UTC time while the device is running.
 *
 * @param epoch_s UTC time in seconds since 1970-01-01.
 * @return 0 on success, negative error code otherwise.
 */
int app_settings_save_rtc_epoch(uint64_t epoch_s);

/**
 * @brief Get the persisted UTC epoch time base (seconds).
 *
 * @return UTC seconds since 1970-01-01, or 0 if not set.
 */
uint64_t app_settings_get_rtc_epoch(void);

/**
 * @brief Get whether the device has ever received a valid UTC Time Sync.
 *
 * Thread-safe atomic read. Remains false on a factory-fresh unit until
 * the first valid Time Sync (or OTA migration from a persisted UTC epoch).
 *
 * @return true if time has ever been synced, false otherwise.
 */
bool app_settings_get_ever_synced_time(void);

/**
 * @brief Mark ever_synced_time in RAM immediately without NVS I/O.
 *
 * Safe to call from BLE GATT callbacks before deferred NVS persistence runs.
 */
void app_settings_mark_ever_synced_time(void);

/**
 * @brief Persist the ever-synced-time flag (`omi/ever_synced_time`).
 *
 * Idempotent no-op when already persisted as 1 so repeated Time Syncs
 * cause zero NVS flash wear.
 *
 * @param synced Non-zero when synced, 0 to clear.
 * @return 0 on success, negative error code otherwise.
 */
int app_settings_save_ever_synced_time(uint8_t synced);

/**
 * @brief Save an LSM6DSL timestamp base for timekeeping across system_off.
 *
 * When epoch_s is non-zero, the base becomes valid; when epoch_s is zero, the
 * stored base is cleared.
 */
int app_settings_save_lsm6dsl_time_base(uint64_t epoch_s, uint32_t imu_timestamp);

/**
 * @brief Get the saved LSM6DSL timestamp base.
 *
 * @param epoch_s Output epoch seconds (0 if not set).
 * @param imu_timestamp Output IMU timestamp counter.
 */
int app_settings_get_lsm6dsl_time_base(uint64_t *epoch_s, uint32_t *imu_timestamp);

/**
 * @brief Persist the capture mute/pause flag (issue #5054).
 *
 * This is the pendant's source of truth. Disconnect must not clear it.
 * 0 = capturing, 1 = muted.
 */
int app_settings_save_muted(uint8_t muted);

/**
 * @brief Get the persisted capture mute/pause flag.
 *
 * Fails closed: 1 until app_settings_init() has loaded the omi subtree, and
 * after any init/load failure that leaves the stored value unknown.
 *
 * @return 1 when muted, 0 otherwise.
 */
uint8_t app_settings_get_muted(void);

#define MAX_DEVICE_NAME_PAYLOAD_LEN 25
#define MAX_DEVICE_NAME_LEN (MAX_DEVICE_NAME_PAYLOAD_LEN + 1) /* 26 bytes including null-terminator */

/**
 * @brief Save the device name setting to onboard persistent storage.
 *
 * @param name The new device name (null-terminated string, up to 25 UTF-8 bytes payload).
 * @return 0 on success, negative error code otherwise.
 */
int app_settings_save_device_name(const char *name);

/**
 * @brief Get the current persisted device name.
 *
 * @return The current device name string, or empty string if not set.
 */
const char *app_settings_get_device_name(void);

#endif // SETTINGS_H
