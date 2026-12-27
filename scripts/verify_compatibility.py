"""Schema + independent reader checks for optional timing and multilingual CVs."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
from lxml import etree
from pympi import Eaf
from verify_interop import (example_xml, expected_row, graph_defaults, load_schemas,
                            semantic, split_case, verify_rows)


def expected_compatibility(version, language, times):
    root = example_xml("compatibility", "fixture")
    graph_defaults(root, version)
    if version == "2.8":
        root.remove(root.find("REF_LINK_SET"))
    else:
        root.find("REF_LINK_SET/CROSS_REF_LINK").set("REF1", "utterance1")
    for slot, value in zip(root.findall("TIME_ORDER/TIME_SLOT"), times, strict=True):
        if value is None:
            slot.attrib.pop("TIME_VALUE", None)
        else:
            slot.set("TIME_VALUE", str(value))
    root.find("LINGUISTIC_TYPE").set("TIME_ALIGNABLE", "true")
    root.find(".//ALIGNABLE_ANNOTATION").set("ANNOTATION_ID", "utterance1")
    tag = root.find(".//REF_ANNOTATION")
    tag.set("CVE_REF", "verb")
    tag.set("LANG_REF", language)
    entry = root.find(".//CV_ENTRY_ML[@CVE_ID='verb']")
    tag.find("ANNOTATION_VALUE").text = entry.findtext(f"CVE_VALUE[@LANG_REF='{language}']")
    return root


def verify(block, index, schemas, directory):
    text, data, csv_text = split_case(block)
    root = etree.fromstring(text.encode("utf8"))
    version = ["2.8", "3.0"][index // 8]
    assert root.get("VERSION") == root.get("FORMAT") == version
    schemas[version].assertValid(root)
    path = directory / (str(index) + ".eaf")
    path.write_bytes(text.encode("utf8"))
    independent = Eaf(str(path))
    language = ["zho", "eng"][index % 2]
    mode = (index // 2) % 4
    lo = 0 if mode < 2 else None
    mid = 400 if mode == 0 else None
    hi = 1000 if mode < 3 else None
    assert semantic(root) == semantic(expected_compatibility(version, language, (lo, mid, hi))), index
    root_id = "utterance1"
    expected = [
        expected_row("speech tier", [root_id], (lo, hi), "你好"),
        expected_row("words", [root_id, "w1"], (lo, mid), "你"),
        expected_row("words", [root_id, "w2"], (mid, hi), "好", 1),
        expected_row("pos", [root_id, "w1", "p1"], (lo, mid), "动词" if language == "zho" else "verb"),
    ]
    count = verify_rows(independent, data, csv_text, expected, {"speech tier", "words"})
    cv = independent.controlled_vocabularies["POS"]
    assert len(cv[1]) == 2
    assert set(independent.languages) == {"zho", "eng"}
    assert independent.media_descriptors[0]["TIME_ORIGIN"] == "-100"
    assert independent.linked_file_descriptors[0]["TIME_ORIGIN"] == "-20"
    assert independent.lexicon_refs["lex"]["LEXICON_ID"] == "lex1"
    tag = root.find(".//REF_ANNOTATION[@ANNOTATION_ID='p1']")
    assert tag.get("CVE_REF") == "verb" and tag.get("LANG_REF") == language
    assert tag.findtext("ANNOTATION_VALUE") == ("动词" if language == "zho" else "verb")
    if root.get("VERSION") == "3.0":
        assert root.find(".//CROSS_REF_LINK").get("REF1") == "utterance1"
    return count


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", default="wasm-gc")
    parser.add_argument("--schema-dir", type=Path, default=Path("_build/oracle-schemas"))
    args = parser.parse_args()
    schemas = load_schemas(args.schema_dir)
    output = subprocess.check_output(["moon", "run", "examples/compatibility", "--target", args.target]).decode("utf8")
    cases = output.split("MOONELAN_CASE_END")
    assert len(cases) == 17 and not cases[-1].strip()
    with tempfile.TemporaryDirectory(prefix="moonelan-compatibility-") as temp:
        count = sum(verify(block, i, schemas, Path(temp)) for i, block in enumerate(cases[:-1]))
    foreign_xml = subprocess.check_output(["moon", "run", "examples/foreign", "--target", args.target]).decode("utf8")
    foreign_root = etree.fromstring(foreign_xml.encode("utf8"))
    schemas["3.0"].assertValid(foreign_root)
    schemas["2.8"].assertValid(foreign_root)
    expected = example_xml("foreign")
    graph_defaults(expected, "2.8")
    ann = expected.find(".//ALIGNABLE_ANNOTATION")
    ann.set("CVE_REF", "done")
    ann.set("LANG_REF", "zho")
    ann.find("ANNOTATION_VALUE").text = "完成"
    assert semantic(foreign_root) == semantic(expected)
    assert "TIME_VALUE" not in foreign_root.find("TIME_ORDER/TIME_SLOT").attrib
    assert foreign_root.find(".//ANNOTATION_VALUE").text == "完成"
    assert foreign_root.find(".//ALIGNABLE_ANNOTATION").get("CVE_REF") == "done"
    print(json.dumps({"passed": True, "foreign_generated_documents": 1, "target": args.target, "documents": 16,
                      "annotations": count, "pympi": "1.70.2", "versions": ["2.8", "3.0"]}))


if __name__ == "__main__":
    main()
