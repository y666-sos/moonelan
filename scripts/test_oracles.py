"""Negative controls: corrupted exports must not produce a passing audit."""
import copy
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from verify_compatibility import verify
from verify_conformance import BASE, ECV, ROOT, check_snapshots
from verify_interop import load_schemas, split_case, verify_case


def cases(example):
    output = subprocess.check_output(
        ["moon", "run", "examples/" + example, "--target", "wasm-gc"], cwd=ROOT)
    return output.decode("utf8").split("MOONELAN_CASE_END")[:-1]


class OracleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.schemas = load_schemas(ROOT / "_build/oracle-schemas")
        cls.compat = cases("compatibility")
        cls.corpus = split_case(cases("oracle")[0])

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)

    def test_missing_csv_or_repeated_version(self):
        args = self.schemas, self.directory
        self.assertEqual(verify(self.compat[0], 0, *args), 4)
        with self.assertRaises(AssertionError):
            verify(self.compat[0], 8, *args)  # a second 2.8 document instead of 3.0
        xml, data, csv = split_case(self.compat[0])
        for bad_csv in ("", csv.rsplit("\r\n", 2)[0] + "\r\n", csv + csv.splitlines(True)[1]):
            block = xml + "MOONELAN_XML_END\n" + json.dumps(data) + "\nMOONELAN_JSON_END\n" + bad_csv + "\n"
            with self.assertRaises(AssertionError):
                verify(block, 0, *args)

    def test_schema_valid_xml_corruptions(self):
        args = self.schemas, self.directory
        block = self.compat[14]  # All three time values missing, but slots must be distinct.
        self.assertEqual(verify(block, 14, *args), 4)
        for old, new in [
            ('TIME_SLOT_REF2="边界1"', 'TIME_SLOT_REF2="边界0"'),
            ('PARENT_REF="speech tier"', 'PARENT_REF="words"'),
            ('TIME_UNITS="milliseconds"', 'TIME_UNITS="PAL-frames"'),
            ('>动词</CVE_VALUE>', '>其他</CVE_VALUE>'),
            ('REFS="link1 w2"', 'REFS="notAnyId"'),
        ]:
            with self.subTest(change=new):
                self.assertEqual(block.count(old), 1)
                with self.assertRaises(AssertionError):
                    verify(block.replace(old, new), 14, *args)
        xml, data, csv = self.corpus
        for old, new in [('milliseconds', 'PAL-frames'), ('PARENT_REF="speech"', 'PARENT_REF="words"')]:
            with self.subTest(corpus=new):
                self.assertIn(old, xml)
                with self.assertRaises(AssertionError):
                    verify_case(0, xml.replace(old, new, 1), data, csv, *args)

    def test_duplicate_ids_in_both_exports(self):
        xml, data, csv = self.corpus
        args = self.schemas, self.directory
        self.assertEqual(verify_case(0, xml, data, csv, *args), 22)
        lines = csv.splitlines(True)
        repeated = {**data, "rows": data["rows"][:1] * 22}
        with self.assertRaises(AssertionError):
            verify_case(0, xml, repeated, lines[0] + lines[1] * 22, *args)

    def test_hidden_corruption(self):
        xml, data, csv = self.corpus
        args = self.schemas, self.directory
        for field, value in (("sibling_index", False), ("start_ms", 0.0), ("path", ["utterance_0", "utterance_0"])):
            wrong = copy.deepcopy(data)
            wrong["rows"][0][field] = value
            with self.assertRaises(AssertionError):
                verify_case(0, xml, wrong, csv, *args)
        with self.assertRaises(AssertionError):
            verify_case(0, xml, data, csv.replace("\r\n", "\n"), *args)
        with self.assertRaises(AssertionError):
            verify_case(0, xml, data, csv.replace("speaker_A", "speaker_B"), *args)

    def test_changed_source_and_resource(self):
        snapshots = [BASE, BASE, BASE, BASE, ECV]
        for index, label in ((0, "source mutated"), (4, "external resource mutated")):
            changed = snapshots.copy()
            changed[index] = changed[index].replace('AUTHOR="', 'AUTHOR="other-')
            with self.assertRaisesRegex(AssertionError, label):
                check_snapshots(self.schemas["3.0"], changed)


if __name__ == "__main__":
    unittest.main()
