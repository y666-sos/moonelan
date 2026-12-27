"""Independent schema, pympi and CSV checks on original generated corpora."""
import argparse
import csv
import hashlib
import io
import json
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

from lxml import etree
from pympi import Eaf

if not __debug__:
    raise RuntimeError("Oracle checks require Python assertions; disable -O/PYTHONOPTIMIZE")

SCHEMA_REV = "4e9eb6e0e70e549471816ee30096138ce166a7c3"
SCHEMAS = {
    "2.8": "0cc4790ef04882a7f4acaaf1faad62d38a2c4eeea7396d1ea4255654fcaa4326",
    "3.0": "59e76f90d5840813314b1e635480d044287b811ebd63a40e25cb4e73c6ad72bb",
}


def download_schema(version):
    # Both endpoints refer to the same pinned Git object. The caller verifies
    # the bytes before caching; mismatched content is never retried or used.
    name = f"src/main/resources/mpi/eudico/resources/EAFv{version}.xsd"
    raw = f"https://raw.githubusercontent.com/chschenk/ELAN/{SCHEMA_REV}/{name}"
    api = urllib.request.Request(
        f"https://api.github.com/repos/chschenk/ELAN/contents/{name}?ref={SCHEMA_REV}",
        headers={"Accept": "application/vnd.github.raw+json"},
    )
    requests = (raw, raw, api)
    for attempt, request in enumerate(requests):
        try:
            with urllib.request.urlopen(request, timeout=40) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code != 429 and not 500 <= error.code < 600:
                raise
            if attempt == len(requests) - 1:
                raise
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            if attempt == len(requests) - 1:
                raise
        time.sleep(2 ** attempt)


def load_schemas(directory):
    result = {}
    directory.mkdir(parents=True, exist_ok=True)
    for version, digest in SCHEMAS.items():
        path = directory / ("eaf" + version + ".xsd")
        if not path.exists():
            data = download_schema(version)
            if hashlib.sha256(data).hexdigest() != digest:
                raise ValueError("schema download hash mismatch")
            path.write_bytes(data)
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError("schema cache hash mismatch")
        result[version] = etree.XMLSchema(etree.fromstring(data))
    return result


def example_xml(example, name="xml"):
    # The input literals, never the serialized results, are the reference for
    # workflows that start from existing XML. Ignore MoonBit indentation only.
    source = (Path(__file__).resolve().parents[1] / "examples" / example / "main.mbt").read_text("utf8")
    lines = source.split(f"let {name} =", 1)[1].strip().splitlines()
    literal = []
    for line in lines:
        if not line.lstrip().startswith("#|"):
            break
        literal.append(line.split("#|", 1)[1])
    return etree.fromstring("\n".join(literal).encode("utf8"))


def semantic(e):
    # Ignore only indentation in element-only content. Leaf whitespace is data.
    if len(e):
        assert not (e.text or "").strip() and all(not (c.tail or "").strip() for c in e)
    return (e.tag, sorted(e.attrib.items()), (e.text or "") if not len(e) else "", [semantic(c) for c in e])


def graph_defaults(root, version):
    root.set("VERSION", version)
    root.set("FORMAT", version)
    root.set("{http://www.w3.org/2001/XMLSchema-instance}noNamespaceSchemaLocation",
             f"http://www.mpi.nl/tools/elan/EAFv{version}.xsd")
    def default(node, key, value):
        if key not in node.attrib:
            node.set(key, value)

    default(root.find("HEADER"), "TIME_UNITS", "milliseconds")
    for media in root.findall("HEADER/MEDIA_DESCRIPTOR"):
        default(media, "RELATIVE_MEDIA_URL", "")
        default(media, "TIME_ORIGIN", "0")
    for tier in root.findall("TIER"):
        default(tier, "PARTICIPANT", "")
        default(tier, "ANNOTATOR", "")


def expected_span(seed, aid):
    # Closed form from fixture construction, independent of graph resolution.
    if aid.startswith("utterance_"):
        utterance, part = 0, "whole"
    elif aid == "a1":
        utterance, part = 1, "whole"
    elif aid.startswith("tr"):
        utterance, part = int(aid[2:]), "whole"
    elif aid.startswith("g"):
        utterance, part = int(aid[1:]), "gesture"
    else:
        word = aid.split("_")[1] if aid.startswith(("pos_", "morph_")) else aid
        utterance, part = int(word[1]), int(word[2])
    lo = seed * 4000 + utterance * 1500
    mid = lo + 300 + seed % 100
    start, end = {
        "whole": (lo, lo + 1000), "gesture": (lo + 100, lo + 200),
        0: (lo, mid), 1: (mid, lo + 1000),
    }[part]
    return start * 3 // 2 + seed, end * 3 // 2 + seed


def expected_row(tier, path, span, value, index=0, participant=""):
    return {"tier": tier, "participant": participant, "id": path[-1],
            "parent": path[-2] if len(path) > 1 else None, "root": path[0],
            "path": path, "start_ms": span[0], "end_ms": span[1],
            "sibling_index": index, "value": value}


def corpus_rows(seed):
    # Fixture order is breadth-first by tier, then parent and semantic sibling.
    roots = [f"utterance_{seed}", "a1"]
    words = [[root, f"w{i}{j}"] for i, root in enumerate(roots) for j in range(2)]

    def row(tier, path, value, index=0, participant=""):
        return expected_row(tier, path, expected_span(seed, path[-1]), value, index, participant)

    for i, root in enumerate(roots):
        yield row("speech", [root], f'你好，世界 & "语料" {seed}', i, "speaker_A")
    for path in words:
        j = int(path[-1][-1])
        yield row("words", path, f"word{j}", j, "speaker_A")
    yield row("translation", [roots[0], "tr0"], 'Translation "quoted", 中文\nsecond line')
    yield row("translation", [roots[1], "tr1"], "Hello, world\nline two")
    for i, root in enumerate(roots):
        yield row("gesture", [root, f"g{i}"], "point")
    for path in words:
        for j, value in enumerate(("stem", "suffix")):
            yield row("morphology", path + [f"morph_{path[-1]}_{j}"], value, j)
    for path in words:
        yield row("pos", path + [f"morph_{path[-1]}_0", f"pos_{path[-1]}"], "N")


def expected_corpus_xml(seed, version, rows):
    # Reconstruct the synthetic fixture by slot identity and physical tier
    # order. Equal (or absent) timestamps do not imply interchangeable slots.
    add = etree.SubElement
    root = etree.Element("ANNOTATION_DOCUMENT", AUTHOR="MoonELAN synthetic corpus",
                         DATE="2026-11-11T12:00:00+08:00")
    header = add(root, "HEADER")
    add(header, "MEDIA_DESCRIPTOR", MEDIA_URL="file:///synthetic.wav",
        RELATIVE_MEDIA_URL="./synthetic.wav", MIME_TYPE="audio/x-wav")
    add(header, "PROPERTY", NAME="source").text = "Original synthetic fixture; no personal recordings"
    order = add(root, "TIME_ORDER")
    anchors = {}
    for i, speech in enumerate((f"utterance_{seed}", "a1")):
        a, b = expected_span(seed, speech)
        mid = expected_span(seed, f"w{i}0")[1]
        g1, g2 = expected_span(seed, f"g{i}")
        for key, value in (("s", a), ("m", mid), ("e", b), ("gstart", g1), ("gend", g2)):
            add(order, "TIME_SLOT", TIME_SLOT_ID=f"{key}{i}", TIME_VALUE=str(value))
        anchors[speech] = (f"s{i}", f"e{i}")
        anchors[f"w{i}0"] = (f"s{i}", f"m{i}")
        anchors[f"w{i}1"] = (f"m{i}", f"e{i}")
        anchors[f"g{i}"] = (f"gstart{i}", f"gend{i}")
    tiers = [
        ("speech", "utterance", None, None),
        ("words", "word", "speech", "Time_Subdivision"),
        ("translation", "translation", "speech", "Symbolic_Association"),
        ("morphology", "morphology", "words", "Symbolic_Subdivision"),
        ("pos", "pos", "morphology", "Symbolic_Association"),
        ("gesture", "gesture", "speech", "Included_In"),
    ]
    for name, kind, parent, _ in tiers:
        members = [row for row in rows if row["tier"] == name]
        tier = add(root, "TIER", TIER_ID=name, LINGUISTIC_TYPE_REF=kind, PARTICIPANT=members[0]["participant"])
        if parent:
            tier.set("PARENT_REF", parent)
        if name == "morphology":  # physically reversed pairs; sibling order comes from PREVIOUS
            members = [members[i ^ 1] for i in range(len(members))]
        for row in members:
            aid = row["id"]
            wrapper = add(tier, "ANNOTATION")
            if aid in anchors:
                lo, hi = anchors[aid]
                ann = add(wrapper, "ALIGNABLE_ANNOTATION", ANNOTATION_ID=aid, TIME_SLOT_REF1=lo, TIME_SLOT_REF2=hi)
            else:
                ann = add(wrapper, "REF_ANNOTATION", ANNOTATION_ID=aid, ANNOTATION_REF=row["parent"])
                if row["sibling_index"]:
                    ann.set("PREVIOUS_ANNOTATION", aid[:-1] + "0")
            add(ann, "ANNOTATION_VALUE").text = row["value"]
    for name, kind, _, constraint in tiers:
        timed = name in ("speech", "words", "gesture")
        node = add(root, "LINGUISTIC_TYPE", LINGUISTIC_TYPE_ID=kind, TIME_ALIGNABLE=str(timed).lower())
        if constraint:
            node.set("CONSTRAINTS", constraint)
    for name in ("Time_Subdivision", "Included_In", "Symbolic_Association", "Symbolic_Subdivision"):
        add(root, "CONSTRAINT", STEREOTYPE=name, DESCRIPTION=name)
    graph_defaults(root, version)
    return root


def split_case(block):
    def unique_fields(items):
        obj = dict(items)
        assert len(obj) == len(items), "duplicate JSON field"
        return obj

    text, rest = block.lstrip("\r\n").split("MOONELAN_XML_END", 1)
    dataset, csv_text = rest.split("MOONELAN_JSON_END", 1)
    # Remove only the two println delimiters, retaining the CSV's own CRLF.
    assert csv_text.startswith(("\n", "\r\n")) and csv_text.endswith("\n")
    csv_text = csv_text[2 if csv_text.startswith("\r\n") else 1:]
    csv_text = csv_text[:-2 if csv_text.endswith("\r\n") else -1]
    return text, json.loads(dataset, object_pairs_hook=unique_fields), csv_text


def verify_rows(independent, dataset, csv_text, expected, aligned_tiers):
    # Compare both exports against the fixture, not just against each other.
    assert dataset["schema"] == "moonelan.corpus.v2"
    rows = dataset["rows"]
    ids = [row["id"] for row in expected]
    assert len(set(ids)) == len(expected)
    assert isinstance(rows, list) and len(rows) == len(expected)
    assert [row["id"] for row in rows] == ids, "missing, duplicate or misordered JSON IDs"
    assert set(independent.get_tier_names()) == {row["tier"] for row in expected}
    for tier, (aligned, refs, attrs, _) in independent.tiers.items():
        members = {row["id"] for row in expected if row["tier"] == tier}
        assert (set(aligned), set(refs)) == ((members, set()) if tier in aligned_tiers else (set(), members))

    fields = "tier participant id parent root start_ms end_ms sibling_index value".split()
    reader = csv.DictReader(io.StringIO(csv_text, newline=""), strict=True)
    assert reader.fieldnames == fields
    csv_rows = list(reader)
    assert len(csv_rows) == len(expected), "missing or extra CSV rows"
    canonical = io.StringIO(newline="")
    canonical.write(",".join(fields) + "\r\n")
    writer = csv.writer(canonical, quoting=csv.QUOTE_ALL)
    for index, wanted in enumerate(expected):
        aid, tier = wanted["id"], wanted["tier"]
        actual = rows[index]
        assert actual == wanted, (aid, actual, wanted)
        # In Python False == 0 and True == 1. JSON indices/times must be integers.
        assert all(type(actual[k]) is type(v) for k, v in wanted.items()), aid
        cells = {k: "" if wanted[k] is None else str(wanted[k]) for k in fields}
        assert csv_rows[index] == cells, (aid, csv_rows[index], cells)
        writer.writerow(cells.values())
        aligned, refs, attrs, _ = independent.tiers[tier]
        assert wanted["participant"] == attrs.get("PARTICIPANT", "")
        if tier in aligned_tiers:
            lo, hi, value, _ = aligned[aid]
            assert (independent.timeslots[lo], independent.timeslots[hi]) == (wanted["start_ms"], wanted["end_ms"])
        else:
            target, value, previous, _ = refs[aid]
            assert target == wanted["parent"]
            assert (previous or None) == (aid[:-1] + "0" if tier == "morphology" and aid.endswith("1") else None)
        assert value == wanted["value"], aid
    assert csv_text == canonical.getvalue(), "CSV quoting or line endings"
    return len(expected)


def verify_case(seed, text, dataset, csv_text, schemas, directory):
    xml = etree.fromstring(text.encode("utf-8"))
    version = "3.0" if seed % 2 == 0 else "2.8"
    assert xml.get("VERSION") == xml.get("FORMAT") == version
    schemas[version].assertValid(xml)
    path = directory / (str(seed) + ".eaf")
    path.write_bytes(text.encode("utf-8"))
    independent = Eaf(str(path))
    expected = list(corpus_rows(seed))
    assert len(expected) == 22
    assert semantic(xml) == semantic(expected_corpus_xml(seed, version, expected)), (seed, "EAF fixture mismatch")
    count = verify_rows(independent, dataset, csv_text, expected, {"speech", "words", "gesture"})
    speech = sorted(independent.get_annotation_data_for_tier("speech"))
    translated = sorted(independent.get_ref_annotation_data_for_tier("translation"))
    assert [(a, b) for a, b, _ in speech] == [(a, b) for a, b, _, _ in translated]
    assert independent.media_descriptors[0]["MIME_TYPE"] == "audio/x-wav"
    return count


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", default="wasm-gc", choices=["wasm-gc", "wasm", "js", "native"])
    parser.add_argument("--schema-dir", type=Path, default=Path("_build/oracle-schemas"))
    args = parser.parse_args()
    schemas = load_schemas(args.schema_dir)
    output = subprocess.check_output(
        ["moon", "run", "examples/oracle", "--target", args.target]).decode("utf-8")
    cases = output.split("MOONELAN_CASE_END")
    assert len(cases) == 41 and not cases[-1].strip()
    annotations = 0
    with tempfile.TemporaryDirectory(prefix="moonelan-interop-") as temp:
        for seed, block in enumerate(cases[:-1]):
            annotations += verify_case(seed, *split_case(block), schemas, Path(temp))
    report = {"target": args.target, "documents": 40, "annotations": annotations,
              "schema_versions": list(SCHEMAS), "pympi": "1.70.2", "passed": True}
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    main()
