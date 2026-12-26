---
title: baws
description: The command-line tool of blood-aws - generating the client of a service into a project, listing the catalog, and checking what a project needs on its machine, with the options, the exit statuses, and which generator writes a client for which release of the runtime.
---

# `baws`

*New in 1.1.0, and experimental.* `baws` is one program that does what
[`scripts/add-client.sh`](/reference/scripts#add-client) does for a project outside this
repository, without building a generator first, and that looks at what such a project needs on its
machine. It is written in Blood (<SourceLink path="baws" />, the package `baws`) and carries the
generator of its own release.

```sh
baws add kinesis          # the client of a service, into the project here
baws list kin             # the services of the catalog with `kin` in a name
baws doctor               # what the project needs on this machine, and how to mend it
baws version
```

::: warning Experimental in 1.1.0
`baws` is outside [the compatibility promise](/project/compatibility#not-covered) until it has run
on macOS and Windows: its commands, its options, its exit statuses and what it prints may change in
a minor release. It is built and run in CI on Linux x86-64 and arm64, macOS and Windows; the suite
that generates a client into a project runs on Linux and macOS. The scripts it stands beside are
unchanged, and they are covered: `add-client.sh` and `install-crt.sh` stay through 1.x.
:::

## Getting it {#install}

A release from 1.1.0 on carries a prebuilt `baws` for each supported system. Until then, and at any
commit, it is built from a clone, with the Blood the clone pins and nothing else: it links no CRT.

```sh
blood build baws.main --release -o baws
```

On Linux a program that needs nothing of the machine it runs on is linked against musl
(`musl-dev` on Debian and Ubuntu):

```sh
blood build baws.main --release -o baws --target x86_64-unknown-linux-musl
```

That is one static file of about 2 MB. CI builds it twice, the second time from an empty cache, and
the two have to be the same bytes. `baws` needs no Blood and no `~/.blood` to start: `version` and
`list` run in an empty directory with an empty environment. `add` runs `curl` to download a model
and `blood` to check what it wrote, and both are looked for on the `PATH`.

## Which generator writes the client {#version-rule}

A client is written for one release of the runtime, and a `baws` carries the generator of one
release: its own, which `baws version` prints. So `add` first reads which runtime the project has,
in the entry of `aws` in its `package.lock`.

| The project's `package.lock` has `aws` | `baws add` |
|---|---|
| At the tag of the release this `baws` is of, `refs/tags/vX` | Writes with the generator it carries, and says nothing of it |
| At the tag of a later release of the same major version | Writes with the generator it carries, which that runtime [still compiles](/project/compatibility#generated-yours), and says so in one line: the `baws` of that release reads later models |
| At the tag of an earlier release, or of another major version | Builds the generator of the project's commit from source, and runs it |
| From a branch, at a commit named with `--rev`, or at a tag that is not that of its version | The same: that commit's generator may be any |
| Not at all | Is refused by the generator, with the two `blood pkg add` lines, status 2 |

Building from source is what `add-client.sh` does: a scratch project that depends on `aws` and
`aws.codegen` at the address and the commit of the lock file, built with the Blood the project pins,
and removed afterwards. It needs `blood` on the `PATH` and takes as long as a build. What the lock
file says is checked before any of it goes to a command: the address has to be one of the forms
Blood writes, and the commit a full commit id. `--build-generator` asks for this path whatever the
project has.

In a clone of this repository, a workspace that holds the runtime itself, `baws add` writes
nothing: it names the command that runs the generator of the clone's sources,
`blood run aws.codegen.main -- add ...`, and ends with status 2.

`list` prints the catalog `baws` carries, that of its release. Run in a project that has the
runtime of another release, it says so in one line on standard error.

## `baws add` {#add}

```text
baws add SERVICE [--project DIR] [--out DIR] [--namespace NAME]
                 [--models-commit COMMIT] [--models-url URL] [--models DIR] [--model FILE]
                 [--skip-runtime-check] [--no-check] [--build-generator]
```

The options are [the generator's](/guide/generating#options), with the same meaning, and one more:

| Option | Meaning |
|---|---|
| `--build-generator` | Build the generator of the commit the project has the runtime at, and run that, as [above](#version-rule) |

`--skip-runtime-check` has `baws` write with the generator it carries without reading the lock
file. The exit statuses are [the generator's](/guide/generating#exit), 0 to 6. When a generator is
built, 1 also says that it did not build, with Blood's own words above the message, and 2 that the
lock file names no runtime, no `blood` was found, or what the lock file says is not to be trusted.

## `baws list` {#list}

```text
baws list [TEXT]
```

One line for each service of the catalog, or for those one of whose names holds `TEXT`: the
directory of its model, the package, the sdkId and the title, with tabs between, and `checked in`
on the services this library has as packages.

| Status | Meaning |
|---|---|
| 0 | The services were printed |
| 1 | The catalog could not be read, or standard output could not be written |
| 2 | The arguments were wrong, or no service has `TEXT` in a name |

## `baws doctor` {#doctor}

```text
baws doctor [--project DIR]
```

Looks at the project in `DIR`, or in the current directory, and at this machine. It changes nothing.
Every line it prints starts with what it is:

- `ok`: something that is in place;
- `note`: something worth knowing that asks for nothing;
- `warning`: one of the warnings [`install-crt.sh`](/reference/scripts#install-crt) gives of
  places that are not root's alone to write. It does not change the exit status;
- `finding`: something to mend. The line ends with the command that mends it.

| Status | Meaning |
|---|---|
| 0 | Nothing to mend |
| 1 | At least one finding |
| 2 | The arguments were wrong, or there is no directory at `DIR` |

What it looks at, in this order:

1. **Blood.** That `blood` is on the `PATH`; that it is the version the project pins, in the
   `toolchain` of the workspace above it or of its `package.blood`; that the project pins one; and
   that the pin is not older than the Blood this `baws` is written for. A later pin is a note.
2. **What fetches.** That `curl` runs, which `add` downloads a model with: a finding when it does
   not. That `gh` runs and that `gh auth status` passes: where it does not, a note says that build
   provenance cannot be checked on this machine. A project builds and runs without `gh`, and the
   SHA-256 of a release's archive is checked without it, so it is nothing to mend and does not
   change the exit status.
3. **The CRT.** That `/usr/local/include/blood-aws-crt` and `/usr/local/lib/blood-aws-crt` are
   there. Where a release's archive was installed, its `MANIFEST.txt` is read: it has to be for
   this system, and every file it lists has to be there with the SHA-256 it lists. A CRT built on
   the machine has no manifest, which is a note. The owners and the modes of the two places and
   of the directories they are in are read with `ls -ldn`, for the warnings. In a clone it looks
   for `aws/crt/vendor` instead. [On Windows](#windows) outside a clone it looks for nothing.
4. **The project.** That it has a `package.blood`; that its `package.lock` has `aws` and
   `aws.crt`; that the two are at one commit; and that the installed CRT is the one the binding is
   built on. A manifest that names the binding's release settles it. One that names another
   release is held against what identifies a CRT: the libraries with their tags and commits, and
   the patches with their SHA-256, as the manifest lists them and as this release builds them
   (<SourceLink path="baws/crt_pins.blood" />, the table of `build-crt.sh`). The same CRT under
   another release's number is a note; another CRT is a finding that names the first thing that
   differs. `baws` knows the table of its own release: for a binding of another release, and for
   a manifest that names no library, the other number stays a finding, and the line says why. A
   runtime of another release than this `baws` is a note, which says what `add` will do.
5. **Generated clients.** Every directory of the project, five levels down and hidden ones left
   out, that holds a `service.blood` the generator wrote. Each is read for its model and for
   [the generator's line](/reference/generated-packages#generator-line):

   | The client | It is |
   |---|---|
   | Of a service the release has as a package | A finding, with the `blood pkg add` line |
   | Written by an earlier generator than the runtime the project has | A finding, with the `baws add` line |
   | Written by a later generator than that runtime | A finding, with the same line: `add` writes with [the generator of the project's runtime](#version-rule) |
   | Written from another model file than the catalog has for the service | A finding, with the `baws add` line |
   | Held against the models of another commit than this `baws` pins, or against none | A note, with the `baws add` line |
   | Without the generator's line: written before 1.1.0 | A note, with the `baws add` line, or without it where the project's runtime is before 1.1.0 itself |
   | Of a model the catalog does not have | A note, which also says when its generator is not that of the project's runtime |

What it does not find: a file under `/usr/local` that the manifest does not list, and a client
written by another build of the same release's generator.

### On Windows {#windows}

A program outside a clone of this repository [does not link there](/project/limits#platform),
wherever the CRT is put. So outside a clone `doctor` looks for no CRT, asks `ls` nothing, and
says so in a note: there is no command that mends it. Everything else is looked at as on Linux and
macOS, and in a clone `aws/crt/vendor` is looked for as anywhere. The commands a finding ends with
are those of Windows: Blood's installer for PowerShell, `winget` for `curl`, and
`sh scripts/build-crt.sh` for the clone's CRT, which runs in Git Bash. A `blood` that is installed
and not on the `PATH` is looked for under `~/.blood/bin` on Linux and macOS only. A generator that
`add` builds from source is `aws-codegen.exe` there.

Which system this is, `baws` reads once, and its tests hand it each of the three: what is
described here is tested on every system the tests run on. It has not been run on Windows by hand.

## `baws version` and `baws help` {#version}

`baws version` prints four things: the release this `baws` is of, the Blood it is written for, the
commit of AWS's models repository its catalog describes, and the line that installs this very
version. `baws help`, `-h` and `--help` print the usage, after a command as well. All end with
status 0. Without a command, or with one `baws` does not have, the usage goes to standard error
and the status is 2.

`baws crt` is named and does nothing yet: installing the CRT comes to `baws` in a later release,
and until then it is [`install-crt.sh`](/reference/scripts#install-crt).

## How it is checked {#checked}

- The tests of the package, `blood test baws`: the arguments and the statuses, which generator a
  lock file leads to, and every finding of `doctor`, present and absent, on a disk and with
  programs that are part of the test. The system is part of the test too: what `baws` does on
  Linux, on macOS and on Windows is tested on each of them.
- [`scripts/crt-pins.sh --check`](/reference/scripts#crt-pins) holds the table of the CRT that
  `doctor` carries against `build-crt.sh` and the patches; `check-add-client.sh` runs it.
- [`scripts/check-add-client.sh --baws PROGRAM`](/reference/scripts#check-add-client) runs the
  suite of `add-client.sh` with a built `baws` in its place, in CI on Linux and macOS.
- CI builds it on the four systems and runs `version` and `list sqs` in an empty directory with an
  empty environment (<SourceLink path=".github/actions/baws/action.yml" />).
