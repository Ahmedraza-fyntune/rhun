#!/usr/bin/env python3
"""Persistence of untitled and unsaved documents across restarts (issue #140)."""
import unittest
from pathlib import Path

host = __import__('ext-host')


class Recovery(host.Host):
    def setUp(self):
        super().setUp()
        # Enable restore_session for recovery tests
        cfg = self.work / 'config/rhun/config'
        cfg.write_text(
            '[files]\nrestore_session = true\nrestore_project = false\n'
            '[updates]\ncheck = false\n[git]\nenabled = false\n',
            encoding='utf-8',
        )

    def state_lines(self, out):
        return [l for l in out if l.startswith('tabs=')]

    def doc_text(self, out):
        i = len(out) - 1 - out[::-1].index('===')
        j = out.index('<eod>', i)
        return '\n'.join(out[i + 1:j]).rstrip('\n')

    def test_untitled_document_persists_across_restart(self):
        # 1. Create an untitled doc, type text, wait for debounced recovery save, and quit
        self.run_editor([
            'cmd new_file',
            'type hello recovery',
            'key Return',
            'type second line',
            'wait 700',
            'quit',
        ], files=())
        # 2. Restart in the same project and verify the untitled doc is restored
        out = self.run_editor([
            'print-state',
            'echo ===',
            'print-doc',
            'quit',
        ], files=())
        st = self.state_lines(out)[-1]
        self.assertIn('tabs=1 ', st, out)
        self.assertIn('dirty=1', st, out)
        self.assertEqual(self.doc_text(out), 'hello recovery\nsecond line')

    def test_multiple_untitled_documents_order_cursor_and_active(self):
        self.run_editor([
            'cmd new_file',
            'type first untitled',
            'cmd new_file',
            'type second untitled',
            'key Left',
            'key Left',
            'key Left',
            'wait 700',
            'quit',
        ], files=())
        out = self.run_editor([
            'print-state',
            'echo ===',
            'print-doc',
            'cmd prev_tab',
            'echo ===',
            'print-doc',
            'quit',
        ], files=())
        st = self.state_lines(out)[-1]
        self.assertIn('tabs=2 ', st, out)
        # Active tab was the second untitled doc, cursor 3 chars from end (col=13)
        self.assertIn('col=13', st, out)
        i1 = out.index('===')
        j1 = out.index('<eod>', i1)
        self.assertEqual('\n'.join(out[i1 + 1:j1]).rstrip('\n'), 'second untitled')
        self.assertEqual(self.doc_text(out), 'first untitled')

    def test_unsaved_edits_on_saved_file_preserved_without_modifying_disk(self):
        f = self.proj / 'notes.txt'
        f.write_text('original\n', encoding='utf-8')
        self.run_editor([
            f'open {f}',
            'key End',
            'key space',
            'type edited',
            'wait 700',
            'quit',
        ], files=())
        # Original file on disk must remain untouched
        self.assertEqual(f.read_text(encoding='utf-8'), 'original\n')
        # Restart restores the unsaved edits and dirty state
        out = self.run_editor([
            'print-state',
            'echo ===',
            'print-doc',
            'quit',
        ], files=())
        st = self.state_lines(out)[-1]
        self.assertIn('dirty=1', st, out)
        self.assertEqual(self.doc_text(out), 'original edited')

    def test_explicit_discard_removes_recovery(self):
        # Create untitled doc and let recovery save it
        self.run_editor([
            'cmd new_file',
            'type temporary note',
            'wait 700',
            'quit',
        ], files=())
        # Restart, then explicitly close & discard ("Don't Save")
        out = self.run_editor([
            'cmd close_tab',
            'click 566 295',
            'print-state',
            'quit',
        ], files=())
        st = self.state_lines(out)[-1]
        self.assertIn('tabs=0 ', st, out)
        # Restart again: discarded untitled doc must NOT reappear
        out2 = self.run_editor([
            'print-state',
            'quit',
        ], files=())
        st2 = self.state_lines(out2)[-1]
        self.assertIn('tabs=0 ', st2, out2)

    def test_saving_clears_recovery(self):
        f = self.proj / 'saved.txt'
        f.write_text('hello\n', encoding='utf-8')
        self.run_editor([
            f'open {f}',
            'key End',
            'key space',
            'type world',
            'wait 700',
            'cmd save',
            'quit',
        ], files=())
        self.assertEqual(f.read_text(encoding='utf-8'), 'hello world\n')
        # Verify .rec file was cleaned up
        rec_files = list((self.work / 'state/rhun').glob('*.rec'))
        self.assertEqual(rec_files, [], rec_files)


if __name__ == '__main__':
    suite = unittest.TestSuite(
        Recovery(name) for name in Recovery.__dict__ if name.startswith('test_')
    )
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    raise SystemExit(0 if result.wasSuccessful() else 1)
