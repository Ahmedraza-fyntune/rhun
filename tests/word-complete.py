#!/usr/bin/env python3
"""Built-in document word completion (issue #139): suggests previously used words and identifiers
while typing or on Ctrl+Space when no language server handles completion."""
import unittest

host = __import__('ext-host')


class WordComplete(host.Host):
    def run_doc(self, filename, text, actions):
        (self.proj / filename).write_text(text, encoding='utf-8')
        actions = [x for a in actions for x in (['echo ===', a] if a == 'print-doc' else [a])]
        return self.run_editor(actions, files=(filename,))

    def doc(self, out):
        i = len(out) - 1 - out[::-1].index('===')
        j = out.index('<eod>', i)
        return '\n'.join(out[i + 1:j]).rstrip('\n')

    def wc_lines(self, out):
        return [l for l in out if l.startswith('complete open=')]

    def test_php_variables_while_typing_and_accept(self):
        php = (
            "<?php\n\n"
            "$data = [\n"
            "    'name' => 'Ahmed',\n"
            "];\n\n"
            "$data_response = [];\n\n"
        )
        out = self.run_doc('test.php', php, [
            'key ctrl+End',
            'type $da',
            'wait 300',
            'print-complete',
            'key Return',
            'print-doc',
        ])
        comp = self.wc_lines(out)[-1]
        self.assertIn('complete open=2 ', comp, out)
        self.assertIn('labels=data|data_response', comp, out)
        self.assertTrue(self.doc(out).endswith('$data'), self.doc(out))

    def test_dynamic_filtering_and_skip_exact_word(self):
        php = (
            "<?php\n"
            "$data = [];\n"
            "$data_response = [];\n\n"
        )
        out = self.run_doc('test.php', php, [
            'key ctrl+End',
            'type $da',
            'wait 300',
            'print-complete',
            'type ta',
            'wait 100',
            'print-complete',
            'key Tab',
            'print-doc',
        ])
        lines = self.wc_lines(out)
        self.assertIn('labels=data|data_response', lines[0], lines)
        # Once '$data' is fully typed, exact match 'data' is not suggested; only 'data_response' remains
        self.assertIn('labels=data_response', lines[1], lines)
        self.assertTrue(self.doc(out).endswith('$data_response'), self.doc(out))

    def test_prioritizes_words_before_cursor(self):
        text = (
            "alpha_before = 1\n"
            "\n"
            "alpha_after = 2\n"
        )
        out = self.run_doc('notes.py', text, [
            'key ctrl+Home',
            'key Down',
            'type al',
            'wait 300',
            'print-complete',
        ])
        comp = self.wc_lines(out)[-1]
        self.assertIn('labels=alpha_before|alpha_after', comp, out)

    def test_ctrl_space_single_char_and_escape(self):
        text = "server_port = 8080\nserver_host = localhost\n"
        out = self.run_doc('app.conf', text, [
            'key ctrl+End',
            'type s',
            'cmd complete',
            'wait 100',
            'print-complete',
            'key Down',
            'key Return',
            'print-doc',
        ])
        comp = self.wc_lines(out)[-1]
        self.assertIn('complete open=2 ', comp, out)
        self.assertIn('server_port', comp, out)
        self.assertIn('server_host', comp, out)
        self.assertTrue(self.doc(out).endswith('server_host'), self.doc(out))

    def test_ignores_pure_numbers_and_works_mid_file(self):
        text = "first_value = 12345\n\nsecond_value = 67890\n"
        out = self.run_doc('mid.txt', text, [
            'key ctrl+Home',
            'key Down',
            'type 12',
            'wait 300',
            'print-complete',
            'key BackSpace',
            'key BackSpace',
            'type fi',
            'wait 300',
            'print-complete',
        ])
        lines = self.wc_lines(out)
        self.assertIn('shown=0 ', lines[0], lines)
        self.assertIn('labels=first_value', lines[1], lines)


if __name__ == '__main__':
    suite = unittest.TestSuite(
        WordComplete(name) for name in WordComplete.__dict__ if name.startswith('test_')
    )
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    raise SystemExit(0 if result.wasSuccessful() else 1)
