# Sources and license boundaries

MoonELAN is an original MIT-licensed implementation by y666-sos. No upstream implementation code or personal corpus was copied into this repository.

| Source | License / status | Actual use |
| --- | --- | --- |
| [Milky2018/xml 0.6.1](https://mooncakes.io/docs/Milky2018/xml) / [source](https://github.com/moonbit-community/xml-mbt) | Apache-2.0, copyright 2025 International Digital Economy Academy | Runtime dependency for XML reading and escaping; the validated EAF serializer handles attribute delimiters and CDATA; downloaded by Moon, not vendored |
| [pympi-ling 1.70.2](https://github.com/dopefishh/pympi) | MIT, copyright 2015 Mart Lubbers | Independent Python reader and behavior reference; test dependency, no copied implementation |
| [lxml 6.0.2](https://github.com/lxml/lxml/tree/lxml-6.0.2) | BSD-3-Clause, copyright 2004 Infrae, with component exceptions listed in the distribution's LICENSES.txt | Independent XML parsing and XSD validation only; no Python package or binary bundled |
| [ELAN](https://archive.mpi.nl/tla/elan) | Upstream application and EAF format specification | Hierarchical annotation model and four stereotypes; no application code copied |
| [EAF 2.8/3.0 XSD mirror](https://github.com/chschenk/ELAN/tree/4e9eb6e0e70e549471816ee30096138ce166a7c3/src/main/resources/mpi/eudico/resources) | Third-party upstream validation material | Downloaded during independent checks into ignored build cache; pinned by commit and SHA-256; not redistributed |

The non-ASCII character boundaries in `xml_id.mbt` describe the XML 1.0 ID repertoire accepted by the interoperability validator. They were measured with synthetic `xs:ID` values against lxml/libxml2, independently of any EAF schema or upstream source code. XML namespace prefixes use the broader XML 1.0 Fifth Edition rules.

`examples/fixture` and all test inputs are original synthetic data. Names such as speaker_A describe synthetic participants. No recording is bundled or fetched.

The XML dependency retains its own Apache-2.0 notices in the dependency distribution. Our MIT license does not relicense dependencies or external verification material. `scripts/verify_interop.py` downloads schemas without running their content as code and disables external XML network access through lxml's default parser; schemas used here have no external includes.

AI was used for research, design, code, tests, debugging and documentation. The account owner remains responsible for correctness and source/license review. No official contest acceptance or absolute ecosystem uniqueness is claimed.


## 0.2.0 compatibility fixtures

`examples/compatibility` and compatibility tests are original synthetic multilingual corpus data designed against the same pinned EAF 2.8/3.0 schemas. `examples/foreign` embeds original synthetic data serialized by pympi-ling 1.70.2, with an optional TIME_VALUE independently omitted using Python ElementTree. No pympi implementation code, external recordings, organizer email or private application is included. Reference links are checked with the EAF 3.0 XSD because pympi does not expose their semantics. Internal CV bindings are independently inspected as XML as well as through pympi's CV model. External CV network fetching is deliberately left to callers.

## Distribution boundary since 0.3.2

The [EAF 3.0 format](https://www.mpi.nl/tools/elan/EAFv3.0.xsd) supplies the interoperable names, types and constraints. This version checks those conventions with handwritten MoonBit predicates, ordered child traversal and reference checks. The independent tests compare behavior against the pinned 2.8 and 3.0 schemas. Neither the XSD files nor a generator or extracted rule table is part of this version's source snapshot or package. No ELAN code, documentation passages, recordings or third-party corpora are included.

Historical versions 0.3.0 and 0.3.1 included `eaf30_generated.mbt` extracted by `scripts/build_eaf30_rules.py`. The [mirror's licensing files](https://github.com/chschenk/ELAN/tree/4e9eb6e0e70e549471816ee30096138ce166a7c3) reference GPL-3.0. No separate grant for redistributing the schema or that extracted table has been established here. This change does not relicense prior artifacts or resolve their status retroactively. Before redistributing those materials, establish applicable rights and comply with any required attribution, modification, license and source obligations.

Keep the project's MIT copyright and permission notice with copies or substantial portions. Dependencies are acquired separately. If bundling the XML dependency, include Apache-2.0, preserve applicable copyright, patent, trademark and attribution notices and any applicable NOTICE, and mark modified files. If separately redistributing the test tools, retain pympi's MIT notice, and lxml's copyright, conditions and disclaimer in the required form for source or binary distributions. Check the shipped lxml exceptions and the licenses of any bundled libraries separately. A reference here does not replace the license texts required for such distributions.
