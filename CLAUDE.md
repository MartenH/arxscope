# arxscope — guide for coding agents

`AGENTS.md` points here; this is the guide. Keep it short and true.

arxscope browses, checks and compares AUTOSAR ARXML models: a command (`cmd/arxscope`) and an
editor (`cmd/arxscope_ui`) over one library (`arxml/`). It is public and is likely to be used
inside companies, on their models. That shapes what may be written down here.

## What never goes into the repository, a commit message or a PR

- **Nothing about a local project.** Runs against real models happen on the user's machine, often
  on a company's model. Do not name such a project, its paths, its directory layout, its
  modules, its build, its tools or the company, in code, comments, docs, test data, commit
  messages, PR titles or PR descriptions. GitHub keeps PR text and the commits PRs point at
  even after a history rewrite, so a mention cannot be taken back.
  - Describe a local run generically: "on a large real-world model", with the effect measured
    (faster, fewer findings, same output). Leave out file counts, sizes and finding counts that
    could identify the model.
  - Examples use neutral names (`model/modules/*/*.arxml`, `/Config/Can`), never real ones.
- **Nothing of one tool.** What the code does follows from the AUTOSAR standard. A tool's project
  files, its findings, its names for things and its way to settle a conflict stay out. Where a
  tool goes beyond the standard, a file the user gives says so: a file list in merge order
  (`@list`), a connections file (`arxml/connections.v`), a merge policy (arxmodel's). The
  examples of such files here use made-up names.
- **No AUTOSAR material.** No AUTOSAR schema (XSD), no ARXML file from AUTOSAR or a vendor, and
  no table generated from either. Tests use the synthetic documents in `testdata/`. Nothing
  claims conformance to an AUTOSAR specification or endorsement by AUTOSAR; the README carries
  the trademark notice.
- **The maintainer's commits are always from marten.hildell@gmail.com**, as author AND as
  committer, never a work address. Contributors use whatever identity they like. Set
  `git config user.email marten.hildell@gmail.com` in the checkout, and
  `git config core.hooksPath .githooks`: `pre-commit` refuses a commit that looks like the
  maintainer under another address, `pre-push` re-checks every commit about to be pushed
  (a rebase or cherry-pick runs no commit hook). A merge in GitHub's web UI makes GitHub the
  committer, so the maintainer merges by pushing a fast-forward instead.

## Build and test

```sh
make            # bin/arxscope and bin/arxscope_ui
make test       # unit tests; the editor's run headless
```

V3 only; `.v-version` and `.vc-version` pin the toolchain, and CI builds with the pinned one, so
test with it before pushing (`V=path/to/v make test`). `v fmt -verify` on what you changed.
`flatxml/` and `arxmodel/` are vendored by `scripts/vendor_arxmodel.sh`, never edited by hand: a
change to them goes to their own repositories first.
