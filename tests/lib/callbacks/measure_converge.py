"""Ansible callback: what every task cost, one JSON line each.

Reads the cgroup ansible-playbook runs in, so run it as a systemd unit of its
own. Tasks run one after another on one host here, so whatever the cgroup spent
between one task's start and the next one's belongs to the first.

Memory is anonymous memory, sampled. The cgroup's own peak counts page cache,
which grows with the machine and says nothing about what a small one needs.

Writes to $MEASURE_CONVERGE: a line per task, then one with the totals.
"""
import json
import os
import threading
import time
from pathlib import Path

from ansible.plugins.callback import CallbackBase

DOCUMENTATION = '''
name: measure_converge
type: aggregate
short_description: Record what each task cost
description: [Record what each task cost.]
'''


def cgroup():
    path = Path('/proc/self/cgroup').read_text().split('::', 1)[1].strip()
    return Path('/sys/fs/cgroup') / path.lstrip('/')


class Meter:
    def __init__(self):
        self.group = cgroup()
        self.anon = 0
        threading.Thread(target=self.sample, daemon=True).start()

    def field(self, file, name):
        try:
            for line in (self.group / file).read_text().splitlines():
                key, _, value = line.partition(' ')
                if key == name:
                    return int(value)
        except (OSError, ValueError):
            pass
        return 0

    def sample(self):
        while True:
            self.anon = max(self.anon, self.field('memory.stat', 'anon'))
            time.sleep(0.25)

    def written(self):
        try:
            text = (self.group / 'io.stat').read_text()
        except OSError:
            return 0
        # dm and the disk under it both count the same write, so take the largest.
        return max((int(word[7:]) for line in text.splitlines()
                    for word in line.split() if word.startswith('wbytes=')), default=0)

    @staticmethod
    def received():
        total = 0
        for line in Path('/proc/net/dev').read_text().splitlines()[2:]:
            name, _, rest = line.partition(':')
            if name.strip() != 'lo':
                total += int(rest.split()[0])
        return total

    def read(self):
        return {'seconds': time.monotonic(),
                'cpu_seconds': self.field('cpu.stat', 'usage_usec') / 1e6,
                'rx_bytes': self.received(), 'written_bytes': self.written()}


class CallbackModule(CallbackBase):
    CALLBACK_VERSION = 2.0
    CALLBACK_TYPE = 'aggregate'
    CALLBACK_NAME = 'measure_converge'
    CALLBACK_NEEDS_ENABLED = True

    def __init__(self):
        super().__init__()
        self.out = open(os.environ['MEASURE_CONVERGE'], 'w')
        self.meter = Meter()
        self.first = self.before = self.meter.read()
        self.task, self.play, self.peak = None, '', 0

    def write(self, record, now, before, peak):
        for key, value in now.items():
            record[key] = round(value - before[key], 3)
        record['memory_peak'] = peak
        self.out.write(json.dumps(record) + '\n')
        self.out.flush()

    def finish(self):
        now, peak = self.meter.read(), self.meter.anon
        self.meter.anon = self.meter.field('memory.stat', 'anon')
        self.peak = max(self.peak, peak)
        if self.task:
            self.write(self.task, now, self.before, peak)
        self.before = now

    def v2_playbook_on_play_start(self, play):
        self.play = play.get_name()

    def begin(self, task):
        self.finish()
        self.task = {'play': self.play, 'task': task.get_name(),
                     'file': (task.get_path() or '').rpartition('/gatherd/')[2]}

    def v2_playbook_on_task_start(self, task, is_conditional):
        self.begin(task)

    def v2_playbook_on_handler_task_start(self, task):
        self.begin(task)

    def v2_playbook_on_stats(self, stats):
        self.finish()
        self.write({'total': True}, self.meter.read(), self.first, self.peak)
        self.out.close()
