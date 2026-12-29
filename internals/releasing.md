# Releasing mvsMF

The ecosystem-wide rules (id format, burned ids, `DELETE`, the
element-ownership wall, `LIST`) and the mvsmf FMID row with its install
record are in `~/repos/mvs/.workspace/context/smp.md`; `.github/workflows/release.yml` (mbt's `release3.yml`) publishes a tag as a
release. This file holds the release rules that are particular to mvsmf. Read it, and `smp.md`, before cutting a release.

## The DD name of the target library

From 1.5.0 SMP installs `MVSMF.LINKLIB` through the DD name `ZMFLINK`
(`[smp] target_dd`). The releases up to 1.4.2 used the default, `LINKLIB`,
which the SMPAPP procedures use for `SYS1.LINKLIB` (mvsmf#654). SMP stores the
DD name with every module it installs, so the `DELETE` of a level up to 1.4.2
still goes by `LINKLIB`:

```toml
[smp.predecessor]
LINKLIB = "MVSMF.LINKLIB"
```

mbt writes it as a `//HMASMP.LINKLIB` statement ahead of the others into the
`APPLY CHECK`, `APPLY` and `ACCEPT` steps. **The table is for the move of the
DD name only and is removed after it.** It stays as long as `delete` names a
release installed through `LINKLIB` (1.4.2 or older) and goes once the list
names none. A patch release 1.5.1 whose `delete` names `TZMF150` and `TZMF142`
still needs it. The DD name itself does not change again.

Without the table the upgrade looks successful and is not: measured on MVS/CE
with a stand-in member `MVSMF` in `SYS1.LINKLIB`, the `APPLY` ended RC 04 with
the usual `HMA2240` line and had deleted the stand-in. `HMA2240` names the DD,
not the data set, so it is no check. Check the member list of the library.

## Release acceptance: the package the CI builds

Board decision of 2026-11-08, after mvsMF 1.4.1 and FTPD 1.3.4 were
published with guides that described a different install job than the one
in the package.

**The release is accepted on the package the CI builds, never on one built
locally.** `release.yml` runs mbt's reusable `release3.yml`, which installs
the newest mbt 3 release at the time of the run; that one fetches and runs
the release `[toolchain] mbt` names (`3.2.1`, an exact pin), and packages
with it. A local build still differs where its cc370 or libc370 differ, or
where `MBT_NO_SWITCH=1` keeps another mbt. The former pin `"3.0"` was
satisfied by any 3.0.x, so an older local mbt did not switch and built a
package of its own. That is how it went
wrong twice: the candidates were packaged locally by an mbt whose install
job still ran the `ACCEPT`; the published packages (mbt 3.0.1,
mvslovers/mbt#328) have an install job that ends after the `APPLY` and a
separate accept job, `mvsmf-<version>-accept.jcl` (job `MVSMFACC`: `GUARD`,
`ACCEPT`, `CLEANUP`), and nobody had compared the guides with them.

- What is measured for the release (first install, upgrade, removal, the
  guides, the release page) is the artefact of the release run
  (`gh release download vX.Y.Z -R mvslovers/mvsmf`, checksums against the
  assets) or a CI build of the same commit. A local `mbt package` is a
  development aid; its output is no evidence for a release, whichever mbt
  built it.
- The CI builds the package only in the release run today (`build3.yml`
  runs the build and the tests; mvslovers/mbt#369 asks for a package
  artifact). Until then the acceptance of the package happens after the
  tag, on the published assets, before the approved page text goes on the
  release page. Record on the release issue the mbt version from the log
  of the release run and the checksums of the files that were tested.
- Before anything is run, compare the package with the guides: the file
  list of the archive against the file tables of `docs/installation.md`, `docs/uninstall.md`, `ug-install.typ` and `ug-remove.typ`, and the steps of
  each job (the comment header of every `.jcl` lists them) against the step
  tables and the upgrade and removal instructions. A difference is a stop:
  the release goes back to the board, and the page is not published as it
  is.
- A text that describes a job it was not measured with says so and names
  the package it was measured with.
