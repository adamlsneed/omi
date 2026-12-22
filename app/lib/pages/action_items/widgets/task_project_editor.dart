part of 'task_projects_sheet.dart';

// A project needs a real first task. Keep both choices in a single draft and
// retain the saved task ID if only the second write needs to be retried.
class _ProjectEditor extends StatefulWidget {
  const _ProjectEditor({required this.provider, required this.current, this.rename, this.anchor, this.draft = false});
  final ActionItemsProvider provider;
  final bool Function() current;
  final ProjectDetail? rename;
  final ActionItemWithMetadata? anchor;
  final bool draft;
  @override
  State<_ProjectEditor> createState() => _ProjectEditorState();
}

class _ProjectEditorState extends State<_ProjectEditor> {
  late final name = TextEditingController(text: widget.rename?.ref.name ?? '');
  final description = TextEditingController();
  ActionItemWithMetadata? chosen;
  ActionItemWithMetadata? saved;
  bool saving = false;
  String? error;
  bool get needsTask => widget.rename == null && !widget.draft && widget.anchor == null;
  bool get duplicate => widget.provider.projects.values.any((p) =>
      p.entityId != widget.rename?.ref.entityId && p.name.trim().toLowerCase() == name.text.trim().toLowerCase());
  bool get canSave =>
      !saving &&
      name.text.trim().isNotEmpty &&
      name.text.trim() != widget.rename?.ref.name &&
      !duplicate &&
      (!needsTask || chosen != null || saved != null || description.text.trim().isNotEmpty);
  @override
  void initState() {
    super.initState();
    if (widget.rename != null) name.selection = TextSelection(baseOffset: 0, extentOffset: name.text.length);
  }

  @override
  void dispose() {
    name.dispose();
    description.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (!canSave || !widget.current()) return;
    final title = name.text.trim();
    if (widget.draft) {
      Navigator.pop<ProjectChoice>(context, (id: null, anchor: null, draftName: title));
      return;
    }
    final provider = widget.provider;
    final current = widget.current;
    final l = context.l10n;
    final rename = widget.rename;
    final taskText = description.text.trim();
    setState(() {
      saving = true;
      error = null;
    });
    FocusScope.of(context).unfocus();
    try {
      if (rename != null) {
        final result = await provider.projectsApi.update(rename.ref.entityId, {'title': title}, current);
        if (!current()) return;
        if (result is ApiSuccess<ProjectDetail>) {
          provider.recordProject(result.data);
          if (mounted) Navigator.pop(context);
          return;
        }
        error = l.taskProjectError;
        return;
      }
      final task = widget.anchor ?? chosen ?? saved ?? (saved = await provider.createActionItem(description: taskText));
      if (!current()) return;
      if (task == null) {
        error = l.failedToCreateActionItem;
        return;
      }
      final id = await provider.createProjectForTask(task.id, title, current);
      if (!mounted || !current()) return;
      if (id == null) {
        error = saved == null ? l.taskProjectCreateFailed : l.projectSavedTaskRetry;
        return;
      }
      Navigator.pop<ProjectChoice>(context, (id: id, anchor: task.id, draftName: null));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> choose(List<ActionItemWithMetadata> available) async {
    FocusScope.of(context).unfocus();
    final result = await showOmiSheet<ActionItemWithMetadata>(
        context: context,
        title: context.l10n.projectChooseTitle,
        builder: (_) => _FirstTaskList(tasks: available, selected: chosen?.id));
    if (mounted && widget.current() && result != null) {
      setState(() {
        chosen = result;
        error = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final available = needsTask
        ? widget.provider.actionItems
            .where((t) => t.workstreamId == null && !t.id.startsWith('temp_') && !t.completed)
            .toList(growable: false)
        : const <ActionItemWithMetadata>[];
    final task = widget.anchor ?? saved ?? chosen;
    final initial = widget.rename?.ref.name ?? '';
    final editing = widget.rename != null;
    final compact = editing || widget.draft;
    final label = editing || widget.draft
        ? l.save
        : error == null
            ? l.projectCreateAction
            : l.tryAgain;
    Widget field(TextEditingController controller, String hint, IconData icon, {bool first = false}) => TextFormField(
          key: ValueKey(first ? 'project_name_field' : 'project_first_task_field'),
          controller: controller,
          autofocus: first,
          enabled: !saving,
          maxLength: first ? 256 : 4096,
          maxLines: first ? 1 : 2,
          minLines: 1,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: first && needsTask && task == null ? TextInputAction.next : TextInputAction.done,
          onChanged: (_) => setState(() => error = null),
          onFieldSubmitted: (_) {
            if (!first || compact) submit();
          },
          style: OmiType.body,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: OmiType.callout.copyWith(color: OmiColors.textTertiary),
            counterText: '',
            prefixIcon: Icon(icon, size: 20, color: OmiColors.textSecondary),
            filled: true,
            fillColor: OmiColors.surface2,
            border: const OutlineInputBorder(borderSide: BorderSide.none, borderRadius: OmiRadius.mdAll),
            errorText: first && name.text.trim().isNotEmpty && duplicate ? l.projectAlreadyExists : null,
            errorMaxLines: 3,
          ),
        );
    return OmiEditSheet(
        title: editing ? l.taskProjectRename : l.taskProjectNew,
        isDirty: name.text != initial || description.text.isNotEmpty || chosen != null,
        enabled: !saving,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Flexible(
              child: SingleChildScrollView(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: OmiSpacing.sm),
            field(name, l.taskProjectName, Icons.folder_outlined, first: true),
            if (!compact) ...[
              const SizedBox(height: OmiSpacing.lg),
              Text(l.projectFirstTask, style: OmiType.subhead.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: OmiSpacing.xs),
              if (task == null)
                field(description, l.newTask, Icons.add_task_rounded)
              else
                DecoratedBox(
                    decoration: BoxDecoration(color: OmiColors.surface2, borderRadius: OmiRadius.mdAll),
                    child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
                        child: Row(children: [
                          Icon(Icons.check_circle_outline_rounded, color: OmiColors.textSecondary, size: 20),
                          const SizedBox(width: OmiSpacing.sm),
                          Expanded(
                              child: Text(task.description,
                                  style: OmiType.callout, maxLines: 3, overflow: TextOverflow.ellipsis)),
                          if (chosen != null && saved == null)
                            OmiIconButton(
                                label: l.clearSelection,
                                icon: const Icon(Icons.close),
                                onPressed: saving ? null : () => setState(() => chosen = null))
                          else
                            const SizedBox(width: OmiSpacing.xs),
                        ]))),
              if (available.isNotEmpty && saved == null && chosen == null && description.text.trim().isEmpty)
                Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OmiButton.tertiary(
                        label: l.projectChooseTask,
                        icon: Icons.search_rounded,
                        onPressed: saving
                            ? null
                            : () {
                                choose(available);
                              })),
            ],
            if (error != null)
              Padding(
                  padding: const EdgeInsets.only(top: OmiSpacing.xs),
                  child: Semantics(
                      liveRegion: true, child: Text(error!, style: OmiType.subhead.copyWith(color: OmiColors.danger)))),
          ]))),
          const SizedBox(height: OmiSpacing.md),
          Row(children: [
            Expanded(
                child: OmiButton.secondary(
                    label: l.cancel, expand: true, onPressed: saving ? null : () => Navigator.pop(context))),
            const SizedBox(width: OmiSpacing.sm),
            Expanded(
                flex: compact ? 1 : 2,
                child: OmiButton(
                    key: const Key('project_submit'),
                    label: label,
                    expand: true,
                    isLoading: saving,
                    onPressed: canSave ? submit : null)),
          ]),
        ]));
  }
}

class _FirstTaskList extends StatefulWidget {
  const _FirstTaskList({required this.tasks, this.selected});
  final List<ActionItemWithMetadata> tasks;
  final String? selected;
  @override
  State<_FirstTaskList> createState() => _FirstTaskListState();
}

class _FirstTaskListState extends State<_FirstTaskList> {
  String query = '';
  late String? selected = widget.selected;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final rows = widget.tasks.where((item) => item.description.toLowerCase().contains(query)).toList(growable: false);
    final choice = rows.where((t) => t.id == selected).firstOrNull;
    return Column(children: [
      const SizedBox(height: OmiSpacing.xs),
      OmiSearchField(
          placeholder: l.searchActionItems, onChanged: (value) => setState(() => query = value.trim().toLowerCase())),
      const SizedBox(height: OmiSpacing.xs),
      Expanded(
          child: rows.isEmpty
              ? SingleChildScrollView(child: OmiEmptyState(icon: Icons.search_off, title: l.noResultsFound))
              : ListView.separated(
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: rows.length,
                  separatorBuilder: (_, __) => Divider(height: 1, color: OmiColors.border),
                  itemBuilder: (context, index) {
                    final t = rows[index];
                    final picked = t.id == selected;
                    return Semantics(
                        selected: picked,
                        button: true,
                        child: InkWell(
                            onTap: () => setState(() => selected = t.id),
                            child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: OmiSpacing.md),
                                child: Row(children: [
                                  Expanded(
                                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(t.description, style: OmiType.callout),
                                    if (t.dueAt != null)
                                      Text(OmiDateFormat.of(context).dayHeader(t.dueAt!.toLocal()),
                                          style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                                  ])),
                                  const SizedBox(width: OmiSpacing.sm),
                                  Icon(picked ? Icons.radio_button_checked : Icons.radio_button_off,
                                      color: picked ? OmiColors.accent : OmiColors.textTertiary, size: 22),
                                ]))));
                  })),
      Padding(
          padding: const EdgeInsets.symmetric(vertical: OmiSpacing.sm),
          child: OmiButton(
              label: l.projectUseTask,
              expand: true,
              onPressed: choice == null ? null : () => Navigator.pop(context, choice))),
    ]);
  }
}
