# arxscope

Browse, check and compare AUTOSAR ARXML models: a command, `arxscope`, and an editor,
`arxscope_ui`, for models of many files.

- **Browse**: every identifiable element by kind, package or words in its path, with its XML, its
  configuration as a tree, what it refers to and what refers to it.
- **Check**: references that do not resolve, required ports nothing feeds, interface copies that
  disagree, one element defined differently in several files, UUIDs used twice.
- **Compare**: two models element by element, by AUTOSAR path, whatever the files look like.
- **Edit**: ECUC values, written back in place, each edit recorded so it can be replayed.

It is fast enough to run on every change: 500 MB of ARXML is parsed, indexed and has its 1.7
million references resolved in under a second ([Benchmark](#benchmark)). It is written in V, on
[flatxml](https://github.com/MartenH/flatxml) (the XML parser) and
[arxmodel](https://github.com/MartenH/arxmodel) (the AUTOSAR merge model), both vendored here.

AUTOSAR is a registered trademark of the AUTOSAR development partnership. arxscope is an
independent project, not affiliated with or endorsed by AUTOSAR, and makes no claim of
conformance to any AUTOSAR specification.

## Commands

```sh
arxscope stats  <file|dir>...           # parse, index, resolve; what does not resolve, and where
arxscope ports  [--connections F] <file|dir>...   # are all required ports connected, to a matching interface?
arxscope diff   [-i UUID] <A> <B>       # what changed, element by element (A and B: file, dir or @list)
arxscope merge  [-i UUID] -o out.arxml <file|dir>...   # all inputs as one document, conflicts listed
arxscope get    <path> <file|dir>...    # print one element (each fragment, if split across files)
arxscope kinds  <file|dir>...           # how many identifiable elements of each kind
arxscope list   <KIND> <file|dir>...    # every element of a kind, with its path and position
arxscope values [--all] <file|dir>...   # every ECUC value with its definition, one a line
arxscope set    [--dry-run] <EDITS> <file|dir>...  # set ECUC values from `path = "text"` lines; all or nothing
```

A directory means every `.arxml` below it. `@list` reads paths from a file, one per line.
Where copies of an element differ the first file counts, so list files highest priority first.
`arxscope -j N <command>` sets how many threads list directories and parse files. The default is
the number of CPUs, up to 16. Hidden directories and files (`.git`, `.history`) are skipped, and so
are symbolic links to directories.

### stats

Lists the references that do not resolve and where they are, the references whose DEST names
another kind of element than the target, and the paths that several files give.

It also lists each UUID that elements at more than one path carry: a copy kept the UUID it was
copied with (a cloned component, an exported twin of a package), and a tool that follows UUIDs
takes the two for one element. An element that several files give is one element; the first copy
that has a UUID gives it. ECUC values and definitions are not looked at.

Two checks of ECUC values find what is valid and usually a mistake: timing or background events
mapped to no task, and parameter values set twice in one container.

### ports

Checks two ways.

**By connectors**: in every composition, each port of each component prototype must be named by an
assembly or delegation connector, and each of the composition's own ports by a delegation or
pass-through connector. A composition split across files (for example, connectors in a file of
their own) is read as one. When a SYSTEM names a root software composition, only the compositions
it instantiates are checked; the rest (a component library loaded with it) is counted as skipped.
Each mode connection is compared too: mode ports go together only when the mode group prototypes
have the same short name and their mode declaration groups the same modes and initial mode (the
groups may be different copies).

**By name**, for models whose compositions are generated later: each required port connects to the
provided port of another component type that has the same port name and the same interface short
name. Since every component usually carries its own copy of an interface, the two copies are
compared: the provider's must have every element the requirer's has, with the same type
(references are compared by target name, documentation is ignored). The check reports ports
with providers in several components, interface copies that differ and, when the model has no
compositions (or with `--by-name-unconnected`), ports without a provider. `--skip-harmless` leaves
out differences that do not change the connection: calibration access, a default written out
against an absent one, an empty wrapper, two types of the same C shape.

It also reports what goes wrong later, when the RTE is generated, compiled or run:

- **dropped**: a connector whose requester needs an element or operation the provider's interface
  lacks. That part may be left unconnected without an error.
- **arg types**: client-server connections whose argument types differ in C shape. Code generated
  for one of the types may not compile for the other.
- **split**: one path defined in several files that disagree. An interface merged from two copies
  that name an operation's argument differently has both arguments, which no file says; of a type
  or a constant, which copy counts is up to the tool. Compared as the RTE uses them: interface
  elements and arguments, the C shape of types, compu scales, constant values, data constraints,
  mode groups.
- **types**: implementation data types of one name with different layouts: one typedef per name, so
  some components get the wrong one.
- **init values**: an init value written as an enum literal that some copy of the type's compu
  method lacks: an error when that copy counts. Grouped by constant.
- **shared arg**: server ports with port-defined argument values connected to several clients: the
  server cannot tell them apart.

`--unused` lists the provided ports nothing connects.

`--connections FILE` is for tools that write connections AUTOSAR has no element for, in admin
data. The file ([arxml/connections.v](arxml/connections.v)) names those groups: connectors in the
root composition with one end in their admin data, often a prototype several compositions down
(AUTOSAR would need a delegation port at every level), and ports unconnected on purpose. Without
the file such connectors are reported as dangling.

In CI, `--write-baseline FILE` writes every finding as a stable key (kind and model path, never a
file position); `--baseline FILE` lists what is new and what is fixed since, and exits 1 on
anything new; `--json FILE` writes the findings. What the match by name finds is among them only
when the model has no compositions: otherwise its connectors decide.

`--graph` lists the connections themselves instead of checking them, one a line, tab separated and
sorted: status, provider, requester, interface, connector. Assembly connectors that name a port of
a composition are followed through the delegation connectors to the atomic components, so a line is
one provider port and one requester port. Pass-through connectors are not followed. Ports are named
by the prototype's path in the composition type that declares it, so a type instantiated twice
shows as one.

| status | |
|---|---|
| `connected` | a provider port and a requester port |
| `open` | one end is a composition port that delegates nowhere inside |
| `mapped` | no connection; a data mapping gives the port a signal |
| `terminated` | no connection, marked as on purpose (`--connections`) |
| `unfed` | a required port with no connection |
| `unused` | a provided port with no connection |
| `dangling` | a connector with an end that does not resolve |

`--graph-html FILE` writes the same as one self-contained web page (no network needed): search a
component, see the components that provide to it on the left and those it provides to on the right,
click a component to move there, a connection for its ports. Unfed ports are listed below, and a
component that has some is marked red; wheel zooms, drag pans.

### diff

Compares elements by AUTOSAR path, not by text. An element is added, removed, or changed in its
own content. Changes are reported as `key: old -> new`, with keys such as
`PARAMETER-VALUES/ECUC-NUMERICAL-PARAM-VALUE[DemEventId]/VALUE`. Order, indentation, comments
and file boundaries do not count. An added or removed subtree is reported once, with a count of
what is inside it (`--all` lists everything). `-i UUID` ignores an attribute that tools
regenerate. `-x ADMIN-DATA` ignores an element.

### merge

Writes all inputs as one document. Where the inputs disagree, the first file in load order wins,
and each disagreement is reported once with both positions. `diff <inputs> <merged>` then differs
only at the reported conflicts.

### values and set

`values` lists what a configuration sets, keyed by the definition as well as by where it is, so a
rule written against a module definition finds its values whatever the containers are called. One
line per module configuration, container and parameter or reference value, tab separated: kind,
definition, path.

```text
container	/AUTOSAR/EcucDefs/Can/CanConfigSet/CanController	/Config/Can/CanConfigSet/Controller_A
param	/AUTOSAR/EcucDefs/Can/CanConfigSet/CanController/CanControllerId	/Config/Can/CanConfigSet/Controller_A/CanControllerId = "0"
```

The last column of a `param` or `ref` line is a line `arxscope set` takes (`path = "text"`; a
reference: its target), so a listing makes an edits file:

```sh
arxscope values model | grep -P '^(param|ref)\t' | cut -f3 > edits.txt
```

`set` is all or nothing: it writes no file when a line names an instance reference, a definition
with several values in one container, a value that several files give, or a reference to something
not loaded, and says which lines to leave out. `values` takes a value from the first file that
gives it; `--all` lists what later files give as well.

## Editor

```sh
arxscope_ui [--connections F] [--policy F] [--skip-harmless] [--merge-check] [file|dir|@list|glob]...
```

Load files, pick a kind of identifiable element, pick an element, and read it. The path box and the
command line take what the command takes: files, directories and `@list`, several separated by `;`,
plus globs (`model/modules/*`) and `~`.

- **Views** (the bar under the path box) choose which layers of the model the panels show: BSW
  config, Definitions, Components, Extract, Communication, Diagnostics, Other, each with its
  element count. With all on, a click shows that layer alone; then clicks add or remove layers; All
  resets. References still resolve across the whole model.
- **Kinds, Packages, Search, Files**: elements by kind, by the AR-PACKAGE tree merged over all files,
  or by words in their path (any case, any order); and the files loaded. All but Packages filter as
  you type.
- **XML**: the element, every fragment of one split across files. Above it: Back, Forward, copy
  path, and four lists, each row a click away: Files (its fragments; click copies
  `file:line:col`), References (what it points at), Referenced by, and Same name (the other
  elements of its kind with its name: copies).
- **Tree** shows the element as a configuration: containers as nodes with their definition,
  parameters as `definition = value` rows, references as links that also open in place, with a
  one-line summary of the target beside them; containers with an `...Index` parameter in index
  order; anything else as a tree of its identifiable children and `TAG = text` rows. Its filter
  keeps the rows that have all its words and the nodes leading to them.
- **Edit a value**: a right click on an ECUC parameter or reference value in Tree makes its cell a
  field. Enter applies; Esc, or a click elsewhere, cancels. Applying checks the edit as
  `arxscope set` does, appends its line to the edits file named in File > Record edits to, writes
  the changed file back in place (every byte no edit touched kept) and reloads. The edits file is
  the record: `arxscope set <edits> <inputs>` replays it on other files or a fresh checkout and
  gives the same bytes. An edit the check refuses stays open with its reason.
- **Compare** (`compare A` / `compare B` on the element shown, or `compare` on a Same name row)
  shows two elements by structure, matched by relative path and content by key, a row per added or
  removed element and per changed field; for a TYPE-TREF the C type behind both. Or as a
  side-by-side text diff, UUIDs and position comments left out.
- **Problems** runs what `stats` and `ports` check and lists what they find, grouped by check; a
  click shows the element a problem is about. References whose target is not loaded are grouped by
  the package they point into. `--connections` and `--skip-harmless` fill in the panel's fields, as
  for `ports`; `--merge-check` runs the merge check after each load.
- **Log** lists each load step, the checks and compares with their times.

**Merge check** (in Problems) puts the loaded files together as one merged model with arxmodel, in
a process of its own, and adds what it finds: a value two files give differently, an ordered list
split over files, a role over its most or under its fewest, a reference to the wrong kind,
references that resolve nowhere. Load the project's own files, not generated copies of them as
well: a generated copy that differs is reported as a conflict.

- *AUTOSAR schema dir*: the schema the files declare, from AUTOSAR's published XML schema package,
  which is not shipped here. Until you choose one it is arxmodel's setting (`ARXMODEL_SCHEMA_DIR`,
  else `schema_dir` in `~/.config/arxmodel/config.toml`). With it empty, arxmodel's built-in rules
  are used, which only resolve references.
- *Resolve against*: files loaded only to resolve references, such as module definitions.
- *Policy file*: arxmodel's merge policy (a severity per finding, filters; `--policy` on the
  command line). Empty: its default, which follows the AUTOSAR specification. `arxmodel check
  --policy` reads the same file.

Settings (theme, font size, these fields) are kept in `~/.config/arxscope/ui.cfg` (on Windows and
macOS in the user's configuration folder). After an update, View > Reset layout docks a new panel.

## Install

Each [release](https://github.com/MartenH/arxscope/releases) has the command, one file for Linux
(x64, statically linked) and one for Windows, with their SHA-256 sums:

```sh
curl -fLO https://github.com/MartenH/arxscope/releases/download/v0.1.0/arxscope-v0.1.0-linux-x64
curl -fL https://github.com/MartenH/arxscope/releases/download/v0.1.0/SHA256SUMS | sha256sum -c --ignore-missing
install -m 755 arxscope-v0.1.0-linux-x64 ~/.local/bin/arxscope
```

The editor is built from source, as below.

## Build and test

V3 only. `.v-version` pins the V commit this is built with, `.vc-version` its bootstrap.

```sh
make cli        # bin/arxscope
make ui         # bin/arxscope_ui; needs v-imgui, below
make test       # unit tests; the editor's need v-imgui too (`v test arxml cmd/arxscope`: without)
```

The editor uses [v-imgui](https://github.com/MartenH/v-imgui), Dear ImGui for V on GLFW and
OpenGL 3, as the V module `imgui`. Install it once (its README has Windows and macOS); the command
does not need it.

```sh
sudo apt install g++ pkg-config libglfw3-dev libfreetype-dev libgl1-mesa-dev
git clone https://github.com/MartenH/v-imgui ~/.vmodules/imgui
make -C ~/.vmodules/imgui -j"$(nproc)"
```

Dear ImGui keeps the panel layout in `imgui.ini` in the working directory.
`VIMGUI_MAX_FRAMES=N VIMGUI_SCREENSHOT=x.ppm` draws N frames, saves the last one and exits.
`ARXSCOPE_FONT` and `ARXSCOPE_FONT_SIZE` choose the font (the first system monospace found, 16
pixels). The editor's tests drive it headless, with simulated mouse and keyboard.

A release is cut by pushing a tag equal to v.mod's version (`v0.1.0`) on a commit of main:
`.github/workflows/release.yml` builds the command for Linux and Windows, runs both on the test
data, and publishes them.

## Layout

| | |
|---|---|
| `arxml/` | `Model` (documents and one path index), references, `facts` (content as keyed lines), `diff`, `merge`, `ports`, the connection graph, ECUC values, parallel `find_files`/`parse_files` |
| `cmd/arxscope/` | the command |
| `cmd/arxscope_ui/` | the editor |
| `flatxml/`, `arxmodel/` | vendored, by `scripts/vendor_arxmodel.sh`; never edited here |
| `cmd/gen_arxml/` | writes a synthetic ECUC configuration of a given size (every reference resolves) |
| `cmd/baseline_encoding_xml/` | the same job as `stats` with vlib's `encoding.xml`, for the benchmark |
| `tools/check_vs_expat.py` | compares every element, attribute and text run with expat |
| `tools/bench.sh` | time and peak memory against `encoding.xml`, ElementTree and lxml |
| `testdata/` | synthetic documents (no AUTOSAR or vendor file is checked in) |

## Design

**Documents** are flatxml's: arrays in document order over the memory-mapped file, 32 bytes a node
on ARXML, text decoded only when read. Files are found and parsed on several threads and added to
the model in a fixed order.

**The path index** (`arxml.Model`) stores no strings. Each slot holds the 64-bit FNV-1a hash of a
path and the `(document, node)` it names, 16 bytes in all. The hash of `/A/B` extends the hash of
`/A`, so the index is built in one walk with a small stack. A hit is confirmed by comparing the path
with the element's SHORT-NAME chain, so a hash collision costs a comparison, never a wrong answer.

**Fragments.** One path may occur in several files: an AR-PACKAGE usually does, and the AUTOSAR
schema lets many other elements be split across files too. Every fragment is indexed. `find` answers
the first in load order, `find_all` all of them, and `fragments` lists the later ones (packages left
out) for review. SHORT-NAME must be the first child (the AUTOSAR schema says so). One that is not
first is counted in `misplaced_short_names`, never silently dropped.

**Facts** describe an element's content as `key = value` lines. Diff, merge and the interface
comparison all use them, and they match children the same way:

| child | keyed by |
|---|---|
| identifiable | SHORT-NAME: `ELEMENTS/X[name]` |
| ECUC value | its definition, `...-VALUE[DemEventId]`, plus its value when several share one: the values of a multi-valued parameter are a set |
| list item: a `*-CONDITIONAL` wrapper, the item of a plural container (`DOC-REVISIONS`/`DOC-REVISION`), or a repeated element | its content, `...-CONDITIONAL{/Modules/Os}`, or a hash of it: lists are sets |
| anything else | its name; a single element whose value must agree |

**Merge** (`arxscope merge`) puts fragments together by those keys. ECUC values are merged according
to their definition when it is loaded. If the definition allows only one value, two different values
are a conflict and the first wins. Otherwise the values are a set. Values of a definition that is not
loaded are all kept and reported. The editor's merge check is arxmodel's, by the AUTOSAR schema.

## Benchmark

`tools/bench.sh 500`, with the file warm in the page cache, on an Intel Core Ultra 9 285H under WSL2:

| 500 MB synthetic ECUC ARXML | wall | peak RSS |
|---|---|---|
| **arxscope stats**: parse 378 ms (1.3 GB/s), index 136 ms (510k paths), resolve 1.7M references 375 ms | **0.91 s** | 747 MB, of which 502 MB is the mapped file |
| vlib `encoding.xml` with a path map | 330 s | 6.1 GB |
| Python `xml.etree.ElementTree`, parse only | 6.6 s | 2.5 GB |
| lxml 5.3, parse only | 5.5 s | 2.6 GB |

## Limitations

- XML is not validated by the command, and read leniently where that does not change how a
  well-formed file reads; flatxml's README lists what it accepts.
- A document must be smaller than 4 GiB, because offsets are `u32`.
- Relative references (`BASE="..."`, or none with a default REFERENCE-BASE) are reported as
  relative, not resolved: REFERENCE-BASES are not read yet.
- `arxscope merge` does not read the AUTOSAR schema, so it cannot know which roles may be split or
  which elements are alternatives. It merges any role, and where one input has `UPPER-MULTIPLICITY`
  and another `UPPER-MULTIPLICITY-INFINITE`, it keeps both. Comments are not carried into the merged
  document.
- SHORT-NAMEs are compared case-sensitively.

## Licence

MIT, see [LICENSE](LICENSE). The vendored flatxml and arxmodel are MIT too, by the same author.
`flatxml/xsd/unicode.v` is generated from the Unicode Character Database 15.0.0, © Unicode, Inc.,
under the Unicode licence ([licenses/UNICODE.txt](licenses/UNICODE.txt)).
