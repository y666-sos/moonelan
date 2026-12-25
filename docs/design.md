# Design and invariants

The public model deliberately separates aligned annotations from symbolic references. A reference never duplicates time slots: `resolved_spans` processes parent tiers before children and inherits the referent's span. Tier membership must agree with the direct parent relation. The graph index uses identity maps and a nonrecursive topological pass; tier ordering is deterministic for a fixed stored document.

Temporal validation sorts intervals within each aligned tier, rejects overlap, assigns each child to exactly one containing parent and verifies gapless full coverage for each populated Time_Subdivision group. Empty groups are permitted for incomplete annotation work. A symbolic parent with multiple equal-span children cannot provide an unambiguous temporal child; such a mixed hierarchy is rejected.

Symbolic subdivision is a linked sibling sequence. Validation requires one head, no cross-group predecessor, one successor per predecessor and complete reachability. A single head plus an isolated cycle is rejected by the reachability count. Association tiers permit at most one child per parent and no predecessor.

Edits are transactional at the API boundary: validate input, copy owned arrays, apply complete edits, validate result. Strings and scalar structs are immutable; mutable arrays are copied. Public struct fields remain inspectable, so callers can deliberately build invalid documents; every editing operation rejects those inputs. The library has no shared global state or IO.

Removal walks the annotation parent relation (temporal containment plus symbolic references) in topological order. Cascades remove descendants, and surviving symbolic successors skip removed predecessors. Time subdivision gaps are never silently filled. Tier selection retains full ancestor tiers; utterance extraction starts only at independent annotations and retains complete descendant groups. Both preserve IDs and compact unused times/types.

Corpus rows use topological tiers and sorted parent groups. Within a symbolic group, linked order takes precedence over XML storage order. Paths run from independent utterance to leaf; times remain inherited from the nearest aligned annotation. CSV and JSON are views of this common row model.

The EAF reader is strict about recognized semantics, but is not an XSD validator. The legacy 2.8 graph reader tolerates noncanonical root child order. EAF 3.0 checks the root sequence before graph projection. Both ignore XML comments/processing instructions; output is canonical in EAF schema order. The graph path normalizes namespace hints and formatting; supplied standard constraint descriptions are retained. The new file endpoint preserves schema hints and standard metadata independently of graph policy. See the Chinese README for the exact unsupported subset, budgets and platform requirements.

Worst cases: tier ordering O(T²), temporal containment O(A_child × A_parent), resolution O(A), symbolic validation O(A), sibling sorting O(A log A). Whole-document transactional copies favor correctness and modest corpus editing over incremental large-file workloads. There is no benchmark or throughput claim in this release.


## Optional timing and EAF metadata (0.2.0)

A time slot contains `Int64?`. An unknown boundary is never represented by zero or an interpolated value. With missing boundaries, TIME_ORDER supplies structural coordinates for containment, overlap and subdivision coverage; complete clocks retain the numeric checks. Exact-time APIs fail when their own result is unknown, while `annotation_timing`, `corpus_records` and dataset exports preserve optional boundaries. Timeline resampling touches known values only.

Structured standard metadata lives in `Extensions`: schema-shaped elements, and attributes owned by media/tier/type/annotation identifiers. Known shape, ID uniqueness, language/locale/external/lexicon targets, internal multilingual CV entry/value bindings and reference-link endpoints are validated in the main graph path. Unknown elements remain errors. Metadata arrays are deeply copied by snapshot. Annotation/tier rename updates ownership and reference links; filtering/removal prunes deleted owners and invalid links, including transitive links to deleted links. Shared vocabulary and language definitions are retained.

`set_controlled_value` performs entry/language selection and updates value, CVE_REF and LANG_REF as one validated transaction. Offline external CV references are retained without pretending to have validated remote contents. Callers own resource access. JSON schema v2 makes optional time values explicit; legacy exact `CorpusRow` remains available through `corpus_rows`.

## EAF 3.0 file endpoint (0.3.0)

`EafFile` is a separate structured format model. Since 0.3.2 `grammar.mbt` checks allowable fields and walks child sequences in order. `schema.mbt` checks value domains, namespace bindings, ID/IDREF and EAF keys. The only schema reader is in the independent Python tests. `parse_file` and `write_file` preserve standard semantic content, including frame units, custom constraint descriptions, metadata and CV resources. File validity is separate from graph editing policy: `file_document` explicitly rejects unsupported policy projections rather than silently interpreting frame values as milliseconds.

Time slots, spans and offsets now use Int64; TIME_VALUE remains restricted to the schema's unsignedInt range, while media/link origins use the full signed long range. Signed decimal parsing checks the negative accumulator before arithmetic; resampling checks the final standard range and positive-offset overflow. No boundary is interpolated.

External CV content is caller-supplied EafFile rooted at CV_RESOURCE. A vocabulary with only DESCRIPTION and EXT_REF still requires content resolution. Selection changes text, CVE_REF and LANG_REF transactionally; free text editing removes stale CVE_REF. Missing or ambiguous resources never count as verified. Files with valid grammar but policy-incompatible graphs remain usable through file APIs.

The independent XSD matrix checks all 27 element declarations and 98 attributes, valid and invalid mutations, semantic roundtrips, edit operations and a supplied-resource workflow. This is bounded format conformance evidence, not proof that every ELAN business feature or every possible document is accepted. DTD, vendor extensions, arbitrary xsi derived types and resource-budget excess are explicitly excluded.

## Editing and validation invariants

A type owns its metadata until the type itself is removed, even if no tier currently uses it. `remove_annotation` drops unused time slots but keeps all declared types for reuse. Explicit `compact`, tier removal and extraction prune unused types and their attributes together. A media URL is not a unique key: if any occurrence carries metadata the corresponding group contains one row per occurrence, including empty rows. The writer retains constraints and adds any missing standard declarations needed by edited types. When no constraints were supplied, optional defaults never take an ID already in use.

Time slots use unsigned decimal digits after XML whitespace collapse; media and linked-file offsets remain signed. Empty types reject all character content, unlike containers and simple text. URI checks operate on references, not network locations. `annotations_between` resolves only the selected tier and its anchors.

Vocabulary validation indexes declared and supplied CVs separately. Only external placeholders need an unambiguous supplied source. `CVE_REF` on a reference link uses its set's `CV_REF` and the link/set language, but the description is free text. An annotation's value must match the selected entry. Errors name the binding without copying annotation text.

## Integrity checks in 0.3.4

EAF 3.0 graph import validates the source tree before translating it. XML ID, IDREF(S) and typed scalars use collapsed XML whitespace; ordinary strings, including CV IDs and annotation values, are not trimmed. The file writer normalizes the root dateTime for readers with stricter lexical handling. Structural interchange remains separate from semantic checks on vocabulary sources. A supplied resource cannot turn a time slot, entry ID or ambiguous declaration into a vocabulary document. Free edits cannot verify new text against an unloaded external CV, so they remove just the stale binding on changed annotations.

For a partial timeline the incoming start slots of each aligned end are indexed once. A forward sweep propagates nondecreasing integer lower bounds, requiring one extra millisecond per positive span and checking known anchors and the unsigned upper limit. This takes linear time and space in slots plus annotations. Bounds are never written back. Separate structural ranks merge equal known anchors and intervening slots; unrelated parallel intervals need not consume disjoint time. This is not an interpolation algorithm or a solver that guesses which unrelated unknown subdivision boundaries should coincide.

## Projection and cleanup in 0.3.5

For an unaligned slot referenced by a surviving annotation, equal known bounds prove a tie. A linear scan retains those anchors even without a direct annotation reference. At either end of the timeline the unsigned range supplies the implicit bound. This preserves subdivision continuity without assigning a timestamp.

Graph projection removes validated EAF 3.0 schema hints from the temporary XML tree only. The file API retains the declarations and attributes. A missing TIME_ALIGNABLE flag is inferred from the constraint, never used to override an explicit conflict. Typed whitespace normalization covers every occurrence, including whitespace from numeric character references.
