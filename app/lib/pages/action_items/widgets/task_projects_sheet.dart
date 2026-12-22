// Manage task projects and pick a destination without changing the underlying task draft.
// New projects start with one real task and retain that task across a failed project write.
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/http/api/task_projects.dart';
import 'package:omi/backend/schema/review.dart';
import 'package:omi/backend/schema/schema.dart';
import 'package:omi/pages/entities/entity_page.dart';
import 'package:omi/providers/action_items_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

part 'task_project_editor.dart';

typedef ProjectChoice = ({String? id, String? anchor, String? draftName});

Future<ProjectChoice?> showTaskProjects(BuildContext context,
    {List<ActionItemWithMetadata>? tasks, String? selected, bool deferCreate = false}) {
  final provider = context.read<ActionItemsProvider>();
  final l = context.l10n;
  return showOmiSheet<ProjectChoice>(
    context: context,
    title: tasks == null
        ? l.taskProjects
        : deferCreate || tasks.isEmpty
            ? l.taskProjectPickerTitle
            : l.taskProjectMove,
    builder: (_) => _Projects(provider: provider, tasks: tasks, selected: selected, deferCreate: deferCreate),
  );
}

class _Projects extends StatefulWidget {
  const _Projects({required this.provider, required this.tasks, required this.selected, required this.deferCreate});
  final ActionItemsProvider provider;
  // Null opens management. An empty list is the picker for an unsaved task.
  final List<ActionItemWithMetadata>? tasks;
  final String? selected;
  final bool deferCreate;
  @override
  State<_Projects> createState() => _ProjectsState();
}

class _ProjectsState extends State<_Projects> {
  late final bool Function() current;
  late final provider = widget.provider;
  bool loading = true;
  String? busy;
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  String query = '';
  bool get managing => widget.tasks == null;

  @override
  void initState() {
    super.initState();
    current = provider.projectSession();
    _load();
  }

  Future<void> _load() async {
    await provider.loadProjects();
    if (mounted) setState(() => loading = false);
  }

  Future<void> _run(String id, Future<void> Function() action) async {
    if (!mounted || busy != null || !current()) return;
    setState(() => busy = id);
    try {
      await action();
    } finally {
      if (mounted) setState(() => busy = null);
    }
  }

  void _visit(EntityRef project) {
    if (!mounted || !current()) return;
    final host = Navigator.of(context).overlay!.context;
    Navigator.pop(context);
    openEntityPage(host, project);
  }

  Future<void> _open(String id, {required bool manage}) async {
    final result = await provider.projectsApi.detail(id, current);
    if (!mounted || !current()) return;
    final l = context.l10n;
    if (result is! ApiSuccess<ProjectDetail>) {
      OmiFeedback.error(context, l.taskProjectLoadError);
      return;
    }
    final project = result.data;
    provider.recordProject(project);
    final archived = project.status == 'archived';
    if (!manage) {
      final tasks = widget.tasks!;
      if (project.status != 'open' ||
          (tasks.isEmpty ? project.goalId != null : tasks.any((t) => t.goalId != project.goalId))) {
        OmiFeedback.info(context, archived ? l.projectArchivedHint : l.taskProjectMismatch);
        return;
      }
      Navigator.pop<ProjectChoice>(context, (id: id, anchor: null, draftName: null));
      return;
    }
    showOmiRowMenu(context, title: project.ref.name, actions: [
      OmiMenuAction(icon: Icons.open_in_new_rounded, label: l.open, onSelected: () => _visit(project.ref)),
      OmiMenuAction(
          icon: Icons.edit_outlined,
          label: l.taskProjectRename,
          onSelected: () {
            if (mounted && current()) {
              showOmiEditSheet<ProjectChoice>(
                  context: context,
                  builder: (_) => _ProjectEditor(provider: provider, current: current, rename: project));
            }
          }),
      OmiMenuAction(
          icon: archived ? Icons.unarchive_outlined : Icons.archive_outlined,
          label: archived ? l.taskProjectRestore : l.taskProjectArchive,
          onSelected: () => _run(id, () => _archive(project, !archived))),
    ]);
  }

  Future<void> _archive(ProjectDetail project, bool archive) async {
    if (!current()) return;
    final id = project.ref.entityId;
    final result = await provider.projectsApi.update(id, {'status': archive ? 'archived' : 'open'}, current);
    if (!current()) return;
    if (result is! ApiSuccess<ProjectDetail>) {
      if (mounted) OmiFeedback.error(context, context.l10n.taskProjectError);
      return;
    }
    provider.recordProject(result.data);
    if (mounted && archive) {
      OmiFeedback.undo(context, context.l10n.taskProjectArchived, onUndo: () async {
        if (!current()) return;
        final latest = await provider.projectsApi.detail(id, current);
        if (latest is ApiSuccess<ProjectDetail> && latest.data.status == 'archived' && current()) {
          await _archive(latest.data, false);
        }
      });
    }
  }

  Future<void> _create(ActionItemWithMetadata? anchor) async {
    final draft = widget.deferCreate || widget.tasks?.isEmpty == true;
    final result = await showOmiEditSheet<ProjectChoice>(
        context: context,
        builder: (_) => _ProjectEditor(provider: provider, current: current, anchor: anchor, draft: draft));
    if (!mounted || !current() || result == null) return;
    if (!managing) {
      Navigator.pop<ProjectChoice>(context, result);
      return;
    }
    if (query.isNotEmpty) {
      search.clear();
      setState(() => query = '');
    }
    OmiFeedback.confirm(context, context.l10n.projectCreatedFeedback);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tasks = widget.tasks;
    return ListenableBuilder(
        listenable: provider,
        builder: (context, _) {
          final all = provider.orderedProjects;
          final showSearch = all.length >= 8;
          final options = all.where((p) => !showSearch || p.name.toLowerCase().contains(query));
          final projects = options.where((p) => !provider.archivedProjects.contains(p.entityId)).toList();
          final archived = options.where((p) => provider.archivedProjects.contains(p.entityId)).toList();
          final anchor = tasks?.where((t) => t.workstreamId == null && !t.id.startsWith('temp_')).firstOrNull;
          final canCreate = tasks == null || tasks.isEmpty || anchor != null;
          final moving = !widget.deferCreate && tasks != null && tasks.isNotEmpty;
          final currentProject = moving ? tasks.first.workstreamId : widget.selected;
          final hasCommonChoice = !moving || tasks.every((task) => task.workstreamId == currentProject);
          final empty = managing && all.isEmpty && !loading && !provider.projectsFailed;
          final create = OmiButton(
              label: l.taskProjectNew,
              icon: Icons.add_rounded,
              onPressed: busy == null
                  ? () {
                      _create(anchor);
                    }
                  : null,
              expand: !empty);
          Widget projectRow(EntityRef project) {
            final id = project.entityId;
            final selected = hasCommonChoice && currentProject == id;
            void menu() => _run(id, () => _open(id, manage: true));
            final waiting = busy == id;
            return ListTile(
              key: ValueKey('project_row_$id'),
              contentPadding: EdgeInsets.zero,
              horizontalTitleGap: OmiSpacing.sm,
              minLeadingWidth: 24,
              leading: Icon(Icons.folder_outlined, color: OmiColors.textSecondary, size: 22),
              title: Text(project.name, style: OmiType.callout, maxLines: 2, overflow: TextOverflow.ellipsis),
              selected: !managing && selected,
              trailing: waiting
                  ? const OmiSpinner(size: OmiSpinnerSize.small)
                  : managing
                      ? OmiIconButton(
                          key: ValueKey('project_menu_$id'),
                          icon: const Icon(Icons.more_horiz),
                          label: l.moreOptions,
                          onPressed: busy == null ? menu : null)
                      : selected
                          ? const Icon(Icons.check_rounded)
                          : null,
              onLongPress: managing && busy == null ? menu : null,
              onTap: busy != null
                  ? null
                  : managing
                      ? () => _visit(project)
                      : () => _run(id, () => _open(id, manage: false)),
            );
          }

          Widget noProject() => ListTile(
                contentPadding: EdgeInsets.zero,
                minLeadingWidth: 24,
                horizontalTitleGap: OmiSpacing.sm,
                leading: Icon(Icons.folder_off_outlined, size: 22, color: OmiColors.textSecondary),
                title: Text(l.tasksNoProject, style: OmiType.callout),
                trailing: hasCommonChoice && currentProject == null ? const Icon(Icons.check_rounded) : null,
                onTap: busy != null
                    ? null
                    : () => Navigator.pop<ProjectChoice>(context, (id: null, anchor: null, draftName: null)),
              );
          Widget archivedLabel() => Padding(
                padding: const EdgeInsets.only(top: OmiSpacing.sm),
                child: Text(l.taskProjectArchived, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
              );
          if (empty) {
            return SingleChildScrollView(
                child: OmiEmptyState(
                    icon: Icons.folder_outlined,
                    title: l.projectNoProjects,
                    message: l.projectEmptyHint,
                    action: create));
          }
          return Column(mainAxisSize: MainAxisSize.min, children: [
            if (loading) const LinearProgressIndicator(),
            if (provider.projectsFailed)
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.taskProjectLoadError),
                  trailing: OmiButton.tertiary(label: l.tryAgain, onPressed: _load)),
            if (showSearch)
              Padding(
                  padding: const EdgeInsets.symmetric(vertical: OmiSpacing.xs),
                  child: OmiSearchField(
                      controller: search,
                      placeholder: l.search,
                      onChanged: (s) => setState(() => query = s.trim().toLowerCase()))),
            Flexible(
                child: !showSearch
                    ? SingleChildScrollView(
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                            if (!managing) noProject(),
                            for (final project in projects) projectRow(project),
                            if (archived.isNotEmpty) archivedLabel(),
                            for (final project in archived) projectRow(project),
                          ]))
                    : CustomScrollView(keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, slivers: [
                        if (!managing) SliverToBoxAdapter(child: noProject()),
                        if (query.isNotEmpty && projects.isEmpty && archived.isEmpty)
                          SliverToBoxAdapter(child: OmiEmptyState(icon: Icons.search_off, title: l.noResultsFound)),
                        SliverList.builder(itemCount: projects.length, itemBuilder: (_, i) => projectRow(projects[i])),
                        if (archived.isNotEmpty) ...[
                          SliverToBoxAdapter(child: archivedLabel()),
                          SliverList.builder(
                              itemCount: archived.length, itemBuilder: (_, i) => projectRow(archived[i])),
                        ],
                      ])),
            if (!managing)
              Row(children: [
                if (canCreate)
                  Expanded(
                      child: OmiButton.tertiary(
                          icon: Icons.add_rounded,
                          label: l.taskProjectNew,
                          onPressed: busy == null
                              ? () {
                                  _create(anchor);
                                }
                              : null)),
                Expanded(
                    child: OmiButton.tertiary(
                        icon: Icons.folder_outlined,
                        label: l.taskProjects,
                        onPressed: busy == null
                            ? () {
                                showTaskProjects(context);
                              }
                            : null)),
              ]),
            if (managing)
              Padding(padding: const EdgeInsets.only(top: OmiSpacing.xs, bottom: OmiSpacing.md), child: create),
          ]);
        });
  }
}
