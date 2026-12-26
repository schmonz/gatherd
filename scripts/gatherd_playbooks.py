"""Walk gatherd's playbooks the way Ansible would, for the gates.

visit() emits ('install', names, conditions) for every package a task installs,
in the order it would happen: plays in order, then roles, tasks and post_tasks,
down through import_role and include_tasks. Order and reach are read from the
playbooks themselves and never restated, so moving a block cannot leave a gate
checking yesterday's order.

The fleet's packages are not among them: no task installs those by name.
fleet_list() has them, from group_vars.

A module and not a script: gatherd-check-fleet-packages and
gatherd-assert-packages-declared both import it.
"""
import re

import yaml

ENTRY_POINTS = ('site-core.yml', 'site-async.yml')

# `pacman` and `removed` are both real spellings: `ansible-doc
# community.general.pacman` says "V(absent) and V(removed) remove the
# specified package".
REMOVES = ('absent', 'removed')

VENDORED_VARS = ('vendored_packages', 'vendored_slow_packages')


class CannotRun(Exception):
    """The question could not be asked. Not the same as a clean answer."""


def load(path):
    try:
        return yaml.safe_load(path.read_text()) or []
    except (yaml.YAMLError, OSError) as failure:
        raise CannotRun(f'{path}: will not load ({failure})')


def resolve(condition, arch):
    """True if a `when:` always holds here, False if never, None if unknowable.

    Only the architecture is decided, because it is the one fact a gate can
    know for certain and the one roles/system/tasks/slow.yml turns on.
    Everything else stays opaque and is compared by name.
    """
    text = str(condition).strip()
    if text == 'is_aarch64':
        return arch == 'aarch64'
    if text in ('not is_aarch64', 'not | is_aarch64'):
        return arch != 'aarch64'
    return None


def conditions_of(task, arch, inherited):
    """The conditions guarding a task, or None if it cannot run on this machine."""
    when = task.get('when') if isinstance(task, dict) else None
    if when is None:
        return inherited
    conds = set(inherited)
    for clause in (when if isinstance(when, list) else [when]):
        verdict = resolve(clause, arch)
        if verdict is False:
            return None
        if verdict is None:
            conds.add(str(clause).strip())
    return frozenset(conds)


def role_tasks(root, task, key):
    """The task file an import_role/include_role points at."""
    spec = task[key]
    if isinstance(spec, str):
        spec = {'name': spec}
    name = spec.get('name')
    if not name or '{{' in str(name):
        return None
    entry = str(spec.get('tasks_from', 'main'))
    if not entry.endswith(('.yml', '.yaml')):
        entry += '.yml'
    return root / 'roles' / str(name) / 'tasks' / entry


def included_file(root, current, task, key):
    """The task file an include_tasks/import_tasks points at."""
    spec = task[key]
    if isinstance(spec, dict):
        spec = spec.get('file')
    if not isinstance(spec, str) or '{{' in spec:
        return None
    for candidate in (current.parent / spec, root / spec):
        if candidate.is_file():
            return candidate
    return None


def names_from(value, gv):
    """Resolve a pacman `name:` -- a literal, a list, or a {{ var }} -- to names."""
    out = set()
    for item in ([value] if isinstance(value, str) else (value or [])):
        match = re.fullmatch(r'\{\{\s*(\w+)\s*\}\}', str(item).strip())
        if match:
            out |= set(gv.get(match.group(1)) or [])
        elif '{{' not in str(item):
            out.add(str(item))
    return out


def visit(root, path, gv, arch, conds, seen, events):
    """Emit the install events of one task file, in order."""
    if path in seen:
        return
    seen.add(path)
    for task in flatten(load(path)):
        here = conditions_of(task, arch, conds)
        if here is None:
            continue
        for key in ('ansible.builtin.import_role', 'ansible.builtin.include_role',
                    'import_role', 'include_role'):
            if key in task:
                target = role_tasks(root, task, key)
                if target and target.is_file():
                    visit(root, target, gv, arch, here, seen, events)
        for key in ('ansible.builtin.include_tasks', 'ansible.builtin.import_tasks',
                    'include_tasks', 'import_tasks'):
            if key in task:
                target = included_file(root, path, task, key)
                if target:
                    visit(root, target, gv, arch, here, seen, events)

        pacman = task.get('community.general.pacman')
        if isinstance(pacman, dict) and str(pacman.get('state', 'present')) not in REMOVES:
            events.append(('install', names_from(pacman.get('name'), gv), here))


def flatten(node):
    """Every task under a play or task list, in the order Ansible runs them."""
    if isinstance(node, list):
        for item in node:
            yield from flatten(item)
        return
    if not isinstance(node, dict):
        return
    if 'hosts' in node:                       # a play: this is Ansible's order
        yield from flatten(node.get('pre_tasks'))
        for entry in (node.get('roles') or []):
            # `roles:` entries are bare names or {role: name}; both mean the
            # same thing an import_role task does.
            name = entry.get('role') if isinstance(entry, dict) else entry
            spec = dict(entry) if isinstance(entry, dict) else {}
            spec['name'] = name
            yield {'ansible.builtin.import_role': spec,
                   'name': f'role {name}', 'when': spec.get('when')}
        for section in ('tasks', 'post_tasks'):
            yield from flatten(node.get(section))
        return
    yield node
    for section in ('block', 'rescue', 'always'):
        yield from flatten(node.get(section))


def fleet_vars(gv):
    return [var for var in gv if var.endswith('_packages') and
            (var.startswith('aur_') or var in VENDORED_VARS)]


def fleet_list(gv):
    """[(kind, name)] of everything the fleet builds, in build order, once each."""
    out = []
    for var, names in gv.items():
        if var.startswith('aur_') and var.endswith('_packages'):
            out += [('aur', name) for name in names or []]
    for var in VENDORED_VARS:
        out += [('vendored', name) for name in gv.get(var) or []]
    return list(dict.fromkeys(out))
