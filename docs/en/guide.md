[Supax](README.md) / **Guide** | [العربية](../ar/guide.md)

# Supax guide

The full reference: every command and option, dependencies, programs, workspaces, tests, the cache and safety. File formats are described in [File formats](formats.md).

## Commands

| Command | Arabic | What it does |
|---|---|---|
| `supax new <name> [--lib]` | `supax جديد` | Create a package in a new directory; with `--lib`, a library (below). Inside a workspace, the package is added to its `members` |
| `supax init [name] [--lib]` | `supax هيئ` | Create a package in the current directory; `--lib` as with `new` |
| `supax add <name>[@<version>]`, or `<name> --path <path>`, or `<name> --git <url> [--tag <tag>]`, each with `[--dev] [--dry-run]` and the options [below](#dependencies) | `supax أضف` | Add a dependency to `Supax.toml` (`[dev-dependencies]` with `--dev`) and update `Supax.lock`; nothing changes if it fails. Without `@<version>`, the newest release in the index. In a workspace, a name in `[workspace.dependencies]` or the name of another member is taken from there |
| `supax remove <name> [--dev] [--dry-run]` | `supax احذف` | Remove a dependency (from `[dev-dependencies]` with `--dev`) and update `Supax.lock` |
| `supax fetch` | `supax جلب` | Resolve and fetch dependencies, write `Supax.lock` |
| `supax update [name...] [--precise <version>] [--dry-run]` | `supax حدث` | Re-resolve, ignoring pins (all, or the named ones), and list what changed ([Updating](#updating)). A name that is not a dependency is an error |
| `supax tree [--invert <name>] [--depth <number>] [--duplicates]` | `supax شجرة` | Show the dependency graph ([The dependency tree](#the-dependency-tree)) |
| `supax search [word...] [--limit <number>]` | `supax ابحث` | Search the names in the package index; without a word, list every package ([Finding a package](#finding-a-package)) |
| `supax info <name>[@<version>]` | `supax معلومات` | Show a package: its description, version, license and links ([Finding a package](#finding-a-package)) |
| `supax metadata [--output=<file>] [--relative]` | `supax بيانات` | Write the package graph the compiler reads |
| `supax verify` | `supax تحقق` | Check the cache against `Supax.lock`, offline |
| `supax vendor [<dir>] [--no-delete]` | `supax اجمع` | Copy the remote packages into the project, to build without a network ([Vendoring and mirrors](#vendoring-and-mirrors)) |
| `supax check` | `supax افحص` | Check the programs and every module of the library with the compiler ([below](#libraries)) |
| `supax build` | `supax ابن` | Build the project into `build/bin/` |
| `supax run [--bin <name> \| --example <name>] [-- args]` | `supax شغل` | Build the project, then run one program |
| `supax test [text]` | `supax اختبر` | Run the tests (`@@test` functions) through `sultanc test`: the lib, each program, each example, then each `tests/*.sn`. `text` keeps only tests whose name contains it |
| `supax bench [--bench <name>] [--no-run] [-- args]` | `supax قس` | Build the files in `benches/` optimized, and run them ([Benchmarks](#benchmarks)) |
| `supax fmt [--check]` | `supax نسق` | Format the package's sources with `sultanc fmt` (below) |
| `supax install <name>[@<req>]`, or `--path <dir>`, or `--git <url> [<name>]` | `supax ثبت` | Build a package's programs with `--release` and copy them into `~/.supax/bin` (below) |
| `supax uninstall <package> [--bin <name>]` | `supax أزل` | Remove the programs `supax install` installed for a package |
| `supax clean` | `supax نظف` | Remove the `build/` directory |
| `supax package [--git <url>]` | `supax حزّم` | Check this release (clean tree, `[lib]`, semantic version, no path dependencies) and print its `[[versions]]` entry and file path for the package index |
| `supax publish [--index <dir>] [--git <url>] [--dry-run]` | `supax انشر` | Run the `package` checks, try the release as people who fetch it get it, then write its entry into a local clone of the index; without `--index`, explain the steps. Nothing is uploaded: the registry website is not available yet ([File formats](formats.md#adding-a-version)) |
| `supax yank [<name>@]<version> [--undo] [--index <dir>]` | `supax اسحب` | Yank a version (or undo it) in a local clone of the index; without a name, the package in the current directory ([File formats](formats.md#yanking-a-version)) |
| `supax migrate` | `supax رحّل` | Move `[imports-alias]` into `وحدة` lines in the root files (the compiler no longer reads it) |
| `supax cache [info \| clean [--max-download-age <time>]]` | `supax مخبأ` | Show the git cache (folder, repositories, checkouts, size), or delete it, or only what has not been used for a time ([Cache](#cache)) |
| `supax self uninstall [-y]` | `supax ذاتي أزل` | Remove SultanC as the install script installed it: the install folder (`~/.sultanc`), the Supax home (`~/.supax`) and the `PATH` entry the script added. Asks first; `-y` does not. Like `rustup self uninstall` |
| `supax help [<command>]`, or `supax <command> --help` | `supax مساعدة` | The list of commands, or the usage and every option of one command |

| Option | What it does |
|---|---|
| `--dev` | With `add` and `remove`: the `[dev-dependencies]` table |
| `--locked` | Fail if `Supax.lock` would change |
| `--offline` | Never use the network; use only the cache |
| `--frozen` | `--locked` and `--offline` together |
| `--profile <name>` | Build with this profile ([Profiles](#profiles)) |
| `--features <names>`, `-F`, `--all-features`, `--no-default-features` | Which features to turn on ([Features](#features-and-optional-dependencies)) |
| `--jobs <number>`, `-j` | The most compiler processes at once; without it, the number of processors |
| `--timings` | Write how long each compilation took to `build/timings/timing.html` |
| `--registry <name>` | With `add`, `install`, `search` and `info`: another registry ([Registries](#registries)) |
| `--config <key = value>`, or `--config <file>` | A setting for this run ([Configuration](#configuration)) |
| `--release` | Optimized build: the compiler gets `-O3`, as Cargo's release profile (`opt-level = 3`). Without it nothing is passed, which the compiler treats as `-O0`: fast to compile, every variable readable by a debugger |
| `--ignore-sultanc-version` | Build even if a package asks for a newer compiler ([Compiler version](#compiler-version)) |
| `--bin <name>` | Build or run only this program |
| `--example <name>`, `--examples` | One example, or every example ([Examples](#examples)) |
| `--package <name>`, `-p` | One member of the workspace |
| `--workspace` | Every member of the workspace, with `build`, `check` and `test` |
| `--manifest-path <file>` | The project's `Supax.toml`, instead of searching from the current directory |
| `--dry-run` | With `add`, `remove` and `update`: resolve, show what would change, and write no file |
| `--target <target>`, `-t` | Target platform (the list: `sultanc targets`); output in `build/bin/<target>/` |
| `--quiet`, `-q` | No status lines (Compiling, Finished, Running) |
| `--verbose`, `-v` | Print each compiler command, and name what needed no compiling (`Fresh`). With `info`, also list the dependencies. Not together with `--quiet` |
| `--message-format=human\|short\|json` | Format of the compiler's diagnostics, passed to it as `--diagnostic-format` in `check`, `build`, `run`, `test` and `fmt`. With `json`, Supax prints no status lines, so the error stream holds only the compiler's JSON and Supax's own errors |
| `--color=auto\|always\|never` | Color in the compiler's diagnostics |
| `--lang=ar\|en` | Message language (default Arabic); also `SUPAX_LANG` |

Supax reads these options anywhere before `--`; everything after `--` goes to the program (`run`), to `sultanc test` (`test`) or to the compiler (`build`) unchanged.

The exit status is 2 when the command line or a configuration file is wrong, and 1 when the command itself fails. `run` and `bench` return the status of the program.

Each command takes only its own options and words. Anything else stops it before it does any work: an option of another command, an extra word, an option given twice, or a misspelling, for which Supax suggests the nearest name (`Did you mean "--release"?`).

## Dependencies

```toml
[package]
name = "app"
version = "0.1.0"

[dependencies]
mathx = "1.2"                                                   # from the package index
json  = { git = "https://github.com/someone/sn-json", tag = "v1.2.0" }
log   = { path = "../log" }
```

Version requirements follow Cargo's rules (`"1.2"` means `>=1.2.0, <2.0.0`). The package index is a git repository, `https://github.com/sultan-language/index` by default (`SUPAX_INDEX` changes it); each version in it points to a git commit and a content checksum.

A `path` or `git` dependency can also have a `version`. The package at that place must meet it, and it is used while you develop. A package released to the index is not next to its neighbours any more, so whoever takes it from the index gets that dependency from the index too, by its `version`; `supax package` therefore refuses a path dependency without one.

```toml
[dependencies]
base = { path = "../base", version = "1.4" }
```

`supax add` writes these for you: `--rename <name>` (below), `--features <names>`, `--no-default-features`, `--optional`, `--target <condition>` and `--registry <name>`.

The dependency syntax, the lock file and the cache are described in [File formats](formats.md).

### Under another name

`package` gives the name the package has at its source, when you import it by another:

```toml
[dependencies]
engine = { package = "mathx", version = "1.2" }     # import engine.lib
```

### For some targets only

A dependency under `[target.<condition>.dependencies]` is used only when the build is for a matching target. The condition is a target name (`sultanc targets`), or `cfg(...)` with the same words as `@@cfg` in a source file:

```toml
[target.'cfg(windows)'.dependencies]
winapi = "0.3"

[target.'cfg(all(unix, not(target_os = "macos")))'.dev-dependencies]
fixtures = { path = "../fixtures" }
```

`Supax.lock` holds the packages of every target, so it is the same on every machine. `tree` shows those of this machine; `tree --target <target>` shows another's, and `--target all` shows them all.

### Features and optional dependencies

A feature is a name that turns on parts of a package. The code asks for it with `@@cfg(feature = "json")`.

```toml
[features]
default = ["text"]            # on unless --no-default-features
text = []
json = ["dep:jsonx"]          # brings in the optional dependency
fast = ["mathx/simd"]         # turns on a feature of a dependency
colors = ["term?/colors"]     # the same, but only if term is in for another reason

[dependencies]
mathx = { version = "1.2", features = ["exact"], default-features = false }
jsonx = { version = "1", optional = true }
term = { version = "1", optional = true }
```

- An optional dependency that no feature names with `dep:` has a feature of its own name.
- When several packages ask for one package, it is built once, with every feature they ask for.
- `--features a,b`, `--all-features` and `--no-default-features` choose for the package being built; `<dependency>/<feature>` reaches into a dependency. With several members, a feature applies to the members that have it.
- The compiler knows features for a whole program, not for each package. If two packages in one program have a feature of the same name and only one of them has it on, Supax stops and says so instead of building something else.

### Registries

The configuration can name other indexes, and `registry` takes a package from one of them:

```toml
# .supax/config.toml
[registries.work]
index = "https://git.example.com/work/index"
```

```toml
[dependencies]
tools = { version = "0.3", registry = "work" }
```

- `registry-index = "<url>"` gives the URL itself, for a package others will fetch: they do not have your configuration.
- `add`, `install`, `search` and `info` take `--registry <name>`. `[registry] default = "work"` makes that one the default for these commands; what `Supax.toml` means does not change.
- A registry is a git repository in the format of the [package index](formats.md#package-index). Git handles the sign-in, so a private one works wherever `git clone` does.

### Vendoring and mirrors

`supax vendor` copies every remote package of the project into `vendor/<name>/`, unchanged, and prints the settings that build from there:

```toml
# .supax/config.toml
[source.index]
replace-with = "vendored"

[source.vendored]
directory = "vendor"
```

With these the build needs neither the network nor the cache. `Supax.lock` does not change, and each package is still compared with its checksum: a file edited in `vendor/` stops the build (to change a package, use [`[patch]`](#replacing-a-dependency-patch)). After a change to the dependencies run `supax vendor` again; it removes what is no longer needed, unless `--no-delete`, and leaves folders it did not write alone.

`[source]` can also fetch from another place that holds the same content:

```toml
[source.index]                                  # the usual index
replace-with = "mirror"

[source.mirror]
registry = "https://mirror.example.com/index"

[source.json]
git = "https://github.com/someone/sn-json"      # a git dependency
replace-with = "json-mirror"

[source.json-mirror]
git = "https://mirror.example.com/sn-json"
```

`Supax.lock` keeps the original addresses. `supax vendor` fetches from them too, unless `--respect-source-config`.

### Finding a package

`supax search` looks for words in the names in the package index, and prints each package as a line for `[dependencies]`, with its newest version that is not yanked:

```console
$ supax search json
json = "0.1.2"
$ supax search a --limit 3
arabic = "0.1.2"
archive = "0.1.2"
async = "0.1.2"
… and 12 more (use --limit <number> to see more)
```

- Without a word it lists every package in the index, with no limit unless you give `--limit`.
- With words it shows 10 at most; `--limit` takes 1 to 100. A name must contain every word. The exact name comes first, then the names that start with the first word, then the others, each group in alphabetical order.
- Names are compared as the index compares them: tatweel and the hamza on alef make no difference, nor do upper and lower case in Latin letters.
- A package whose versions are all yanked is shown as a comment (`# name: every version is yanked`).
- The index is refreshed first, as `add` does; `--offline` searches the copy in the cache. The index holds only names and versions, so there are no descriptions here; `supax info` shows one.

`supax info <name>` shows the description, version, license, oldest compiler and links of a package. Inside a project it shows the version the project uses, with the newest one next to it; otherwise the newest in the index. `<name>@<version>` asks for one version, and `--verbose` lists its dependencies too.

### Updating

`supax update` moves the packages of the project, or only the named ones, to the newest versions their requirements accept, and lists each change (`Updating`, `Downgrading`, `Adding`, `Removing`).

- `--dry-run` shows the changes and does not write `Supax.lock`.
- `--precise <version>`, with one name, takes exactly that version, if the requirements accept it. For a git dependency it is a commit. The choice stays in `Supax.lock` until the next `supax update`. A yanked version can be asked for by its number.

```sh
supax update mathx --precise 1.4.0
supax update json --precise 2f3a589
```

### The dependency tree

`supax tree` prints what each member depends on. A package shown before is marked `(*)` and its branches are not repeated.

| Option | What it shows |
|---|---|
| `--invert <name>`, `-i` | The packages that depend on this one, up to the members. `<name>@<version>` when the graph has two versions |
| `--depth <number>` | Only this many levels under the root |
| `--duplicates`, `-d` | Each package in the graph in more than one version, with what depends on each version |

### Replacing a dependency: `[patch]`

`[patch]` in the root `Supax.toml` puts another copy of a package in place of the one the whole graph would use, for example to try a fix before it is released:

```toml
[dependencies]
app_kit = "1"                # depends on mathx = "1"

[patch.index]                                                    # packages from the index
mathx = { path = "../mathx" }

[patch."https://github.com/someone/sn-json"]                     # packages from this repository
json = { git = "https://github.com/me/sn-json", branch = "fix" }
```

- The table name is the source being replaced: `index` (or the index URL), or the URL of a git repository. The entry is a `path` or `git` dependency; for a repository it can also be a version from the index.
- A patch of an index package has its own version, and is used where the requirements accept it. A patch with a new version is so also a way to use a version that is not in the index yet.
- A patch nothing uses gives a warning and is recorded in `Supax.lock`, so the lock stays the same until it is used.
- Only the root of the project or workspace can patch. A `[patch]` in a member gives a warning, and one in a dependency is ignored.

### Dev-dependencies

`[dev-dependencies]` lists packages that only the tests need. It takes the same entries as `[dependencies]`:

```toml
[dev-dependencies]
fixtures = { path = "../fixtures" }
```

- Only the files in `tests/` can import them. A file in `src/` cannot, even inside a `@@test` function, because its imports are part of every build.
- `build`, `check`, `run` and `metadata` leave them out; `supax test` adds them.
- They are resolved and locked in `Supax.lock` like any other dependency. A dependency's own `[dev-dependencies]` are ignored.
- The same key cannot be in both tables. A package in `[dependencies]` is already available to the tests.

## Programs

A project can hold more than one program:

| File | Program | Output |
|---|---|---|
| `src/main.sn` | the package name | `build/bin/<package>` |
| `src/bin/<name>.sn` | `<name>` | `build/bin/<name>` |

`supax build` builds all of them; `--bin <name>` builds one. `supax run` runs `src/main.sn`, or the program `default-run` in `[package]` names; if there is neither and more than one program, pass `--bin`. On Windows the output ends in `.exe`, and for a WebAssembly target (`wasm32-wasi` and the others) in `.wasm`. With `--target`, `supax run` builds the program, but runs it only if this machine can; otherwise it says which target the file was built for.

### Declared programs

A program can also be declared, to put its file elsewhere or to build it only with a feature:

```toml
[package]
name = "app"
default-run = "server"
autobins = false                  # only the declared programs

[[bin]]
name = "server"
path = "src/server/start.sn"      # without it: the usual place

[[bin]]
name = "admin"
required-features = ["admin"]     # skipped without it; an error if asked for by name
```

`[[example]]`, `[[test]]` and `[[bench]]` take the same keys, with `autoexamples`, `autotests` and `autobenches`.

### Profiles

A profile sets how the compiler optimizes. It is read from the root `Supax.toml` of the project or workspace:

```toml
[profile.dev]
opt-level = 1                # 0 to 3

[profile.fast]               # your own: --profile fast
inherits = "release"
opt-level = 2
```

| Profile | Level | Used by |
|---|---|---|
| `dev` | 0 | `build`, `check`, `run` |
| `release` | 3 | `--release`, `install` |
| `test` | from `dev` | `test` |
| `bench` | from `release` | `bench` |

The compiler has no other settings to choose, so any other key gives a warning. The output goes to the same folder whatever the profile.

### Benchmarks

Each `benches/<name>.sn` is a program that measures something and prints the result. `supax bench` builds them with the `bench` profile and runs them one after another; it stops at the first that fails. They can import what `tests/` can. Anything after `--` goes to each program.

### Examples

Each `examples/<name>.sn` is a small program that shows how to use the package. It can import the library by its name, `[dependencies]` and `[dev-dependencies]`.

| Command | What it does |
|---|---|
| `supax run --example <name>` | Build one example and run it |
| `supax build --example <name>`, or `--examples` | Build one, or all, into `build/examples/` |
| `supax check --example <name>`, or `--examples` | Check them |
| `supax test` | Also builds every example, so an example that no longer compiles is found |
| `supax test --example <name>` | Run the tests written in that example |

A plain `supax build` does not build them.

### Compiler version

`sultanc-version` in `[package]` is the oldest SultanC the package builds with: a bare version of one to three numbers.

```toml
[package]
name = "app"
version = "0.1.0"
sultanc-version = "0.3"      # 0.3.0 or newer
```

`build`, `check`, `run`, `test` and `install` compare it with the compiler before they run it, for the package and for all its dependencies, and name each package that asks for more. A development build of the compiler has no number and is always taken. `--ignore-sultanc-version` skips the check. The key only gives a clear message: it does not change which version of a dependency is chosen.

### The package's values in the environment

The compiler, and a program or test that `supax run` or `supax test` starts, get these environment variables. What `Supax.toml` does not have is empty.

| Variable | Value |
|---|---|
| `SUPAX_MANIFEST_DIR`, `SUPAX_MANIFEST_PATH` | The folder of the package, and its `Supax.toml` |
| `SUPAX_PKG_NAME`, `SUPAX_PKG_VERSION` | `name` and `version` |
| `SUPAX_PKG_VERSION_MAJOR`, `_MINOR`, `_PATCH`, `_PRE` | The parts of the version |
| `SUPAX_PKG_AUTHORS` | `authors`, with `:` between them |
| `SUPAX_PKG_DESCRIPTION`, `_HOMEPAGE`, `_REPOSITORY`, `_LICENSE`, `_SULTANC_VERSION` | The same field of `[package]` |

They are there only while Supax runs the program. A program started directly from `build/bin/` does not have them.

### When nothing changed

`build`, `check` and `run` do not run the compiler for a program whose inputs are the same as last time and whose output is still as it was written. They show the compiler's warnings again. The inputs are the content of every `.sn` file of the local packages, the checksums of the fetched ones, the package graph, the compiler, the standard library and the options. Supax always runs the compiler when it cannot know every input: a source that embeds a file or imports C, a folder that is a symbolic link, or arguments after `--`. `test` always builds its tests. The records are in `build/supax/built/`; `supax clean` removes them.

Two Supax processes do not build in one `build/` at the same time: the second prints `Blocking` and waits. The lock is released before a program or a test runs.

### Libraries

`supax new <name> --lib` creates a library instead of a program:

| File | Contents |
|---|---|
| `Supax.toml` | `[lib] path = "src"` |
| `src/<name>.sn` | The root file, which imports `<name>.lib` |
| `src/lib.sn` | A public function and a test for it |

Another package imports it as `<name>.lib`.

`supax check` and `supax build` check every module of the library, whether or not the root file imports it. One `sultanc check` does it, given each module that no other module imports. A module for one system is left out on the others when the import that reaches it has a `@@cfg`:

```sultan
@@cfg(target_os = "windows")
import <name>.windows;
```

A module that nothing imports is checked for every target. A module that only a program imports is checked with that program.

## Formatting

`supax fmt` runs `sultanc fmt` on `src/`, `tests/`, a `main.sn` next to `Supax.toml`, and the `[lib]` folder if it is outside `src/`. With `--check` it changes nothing: it lists the unformatted files and exits with status 1, for CI. At a workspace root without `[package]` it formats every member. It needs no dependencies, so it works offline and without `Supax.lock`.

## Installing programs

`supax install` builds a package with `--release` and copies its programs (`src/main.sn` and `src/bin/*.sn`) into `~/.supax/bin` (`$SUPAX_HOME/bin`), which the installer already put on `PATH`:

| Source | Command |
|---|---|
| A local package | `supax install --path <dir>` |
| A git repository | `supax install --git <url> [<name>] [--tag <tag> \| --branch <branch> \| --rev <commit>]`. Without a name, the last part of the URL (`…/tool.git` → `tool`) |
| The package index | `supax install <name>[@<requirement>]`; without a requirement, the newest release |

- A git or index package is fetched and checked like any dependency (the same cache and checksum), copied into a temporary folder, built there, and the folder is deleted. Unlike a dependency, it does not need `[lib]`. A `--path` package is built in place, in its own `build/`.
- `~/.supax/installed.toml` records each installed program with its package, version and source. `supax install --list` prints it.
- Installing a package again replaces its programs, and removes the ones it no longer has. Supax does not overwrite a file another package installed, or one it did not install, unless you pass `--force`. It never installs a program named `supax` or `sultanc`.
- `supax uninstall <package>` deletes that package's programs; `--bin <name>` deletes one.
- Programs are built for this machine; `--target` is refused.

## Workspaces

Several packages in one repository share one `Supax.lock` at the root, as with Cargo:

```toml
# Supax.toml at the root
[workspace]
members = ["app", "libs/*"]    # "x/*" = every folder under x with a Supax.toml; also ?, [a-z] and **
exclude = ["libs/old"]         # optional
default-members = ["app"]      # optional: what a command at the root acts on
```

| Where you run | `build`, `check`, `test` act on | `run`, `add`, `remove`, `metadata` |
|---|---|---|
| Inside a member | That member | That member |
| A root without `[package]` | Every member (libraries are checked) | Need `-p <name>`; `run --bin <name>` finds the member |
| A root with `[package]` | The root package | The root package |
| A root with `default-members` | Those members | The member, if it is only one |
| Anywhere, with `--workspace` | Every member | |
| Anywhere, with `-p <name>` | That member | That member |

`fetch`, `update`, `verify` and `tree` always cover the whole workspace. Path dependencies between members work as usual, and every member gets the same version of a shared dependency. A package inside the workspace folder that is not in `members` is an error unless it is in `exclude`, and so are two members with one package name. With several members, `--bin`, `--test` and `--lib` pick the members that have that target. All members share one `build/` at the workspace root: programs go to `build/bin/`, and `supax clean` anywhere in the workspace removes it.

### Shared settings

The root can hold values once for all members. A member takes one with `workspace = true`:

```toml
# Supax.toml at the root
[workspace.package]
version = "1.2.0"
license = "MIT"

[workspace.dependencies]
mathx = "1.2"
base = { path = "libs/base" }          # relative to the root
```

```toml
# app/Supax.toml
[package]
name = "app"
version.workspace = true
license.workspace = true

[dependencies]
mathx.workspace = true
base = { workspace = true }
```

`[workspace.package]` can hold `version`, `authors`, `description`, `homepage`, `repository`, `license`, `readme` and `sultanc-version`. A value a member asks for and the root does not have is an error. `[dev-dependencies]` takes from `[workspace.dependencies]` too.

## Configuration

Settings that belong to the machine or the team, not to the package, are read from `.supax/config.toml`:

```toml
[alias]
b = "build --release"
lint = ["check", "--workspace"]

[build]
jobs = 4
target = "wasm32-wasi"

[net]
offline = false

[term]
quiet = false
verbose = false
color = "auto"

[cache]
auto-clean-frequency = "1 day"
```

`[registry]`, `[registries]` and `[source]` are described under [Registries](#registries) and [Vendoring and mirrors](#vendoring-and-mirrors).

The first of these that has a setting wins:

1. the command's own option (`--jobs 2`);
2. `--config "build.jobs = 2"`, or `--config <file>`; the last one given wins;
3. the environment: `SUPAX_BUILD_JOBS` for `build.jobs`, and so on;
4. `.supax/config.toml` in the current directory, then in each directory above it;
5. `config.toml` in the Supax home (`~/.supax`).

A path in a file is relative to the folder that holds `.supax/`. A setting Supax does not know gives a warning.

### Aliases

`[alias]` gives a command line a short name: with the file above, `supax b` is `supax build --release`. An alias can start with another. It cannot take the name of a Supax command.

### Plugins

`supax hello` runs the program `supax-hello`, if there is one in `~/.supax/bin` (where `supax install` puts programs) or on `PATH`. It gets `hello` and then everything after it, and its status is the status of the command. The variable `SUPAX` holds the path of the Supax that started it. `supax help` lists the plugins it finds. Commands and aliases win over plugins.

## Tests

A test is a function marked `@@test` (`@@اختبار`), with no parameters, returning nothing or `result int, Error`. `supax test` runs, in order:

| Target | File | Select with |
|---|---|---|
| lib | the library's root file (`[lib] path` if it is a file, else `<source root>/<package name>.sn`), then each module that no other module imports, when it leads to tests not run yet | `--lib` |
| bin | `src/main.sn` and each `src/bin/<name>.sn` | `--bin <name>` |
| example | each `examples/<name>.sn`: built, and its tests run only when it is chosen | `--example <name>` |
| test | each `tests/<name>.sn`, a separate program that imports the library by its name, and can also import the package's `[dependencies]` and `[dev-dependencies]` | `--test <name>` |

The compiler finds tests in the file and everything it imports, so the tests of every module of a library run. In a package with `[lib]`, a program runs only the tests in its own file, so the library's tests run once. A failing target stops the run and prints the option that reruns it; `--no-fail-fast` runs every target first. `--list` lists the tests without running them, and anything after `--` goes to `sultanc test` as it is.

## Cache

Fetched repositories live in `~/.supax/git` (or `$SUPAX_HOME/git`). Each repository has a lock file, so two Supax processes never write the same repository at once: the second one prints `Blocking` and waits. `supax cache clean` deletes the cache, but refuses while another Supax process is using it; anything needed is fetched again on the next build.

Supax cleans the cache by itself, at most once a day, after a command that builds or fetches: checkouts not used for a month, which it can make again without a network, and repositories not used for three months. It never does so with `--offline`. `auto-clean-frequency` in `[cache]` changes how often: `"never"`, `"always"`, or a time such as `"2 weeks"`. `supax cache clean --max-download-age "3 weeks"` removes at once what has not been used for that long; `--dry-run` only counts it.

## Safety

- Supax never runs anything that comes from a fetched package: no build scripts, git hooks, filters, fsmonitor or `ext::` transport.
- Checkouts ignore system and user git configuration and never create symbolic links.
- Every cached checkout is read-only and has a SHA-256 checksum. It is verified before every use and compared with the checksum recorded in `Supax.lock`.
- A path dependency or a `[lib]` path inside a git package cannot leave its repository.
- Names with hidden direction or zero-width characters are refused. So are names that become one name after identity folding (tatweel removed; آ أ إ folded to ا) while pointing to different packages.

## Source layout

| Folder | Contents |
|---|---|
| `src/main.sn` | Entry point |
| `src/cli/` | Argument parsing, help, command dispatch, plugins, project discovery |
| `src/project/` | `new`, `init`, manifest edits, `migrate` |
| `src/manifest/` | `Supax.toml`, `[workspace]`, `[target]`, `[features]`, `[profile]`, declared programs and TOML reading |
| `src/resolve/` | Graph model, resolution, checks, `Supax.lock`, dependency map, tree, the list of changes |
| `src/registry/` | Version requirements, the package index, search and package information, publishing |
| `src/source/` | Git sources |
| `src/cache/` | Cache and its cleaning, checksums, vendoring |
| `src/build/` | Running the compiler, its version, the project's programs and examples, their environment, profiles, features, parallel builds, benchmarks, skipping a build when nothing changed |
| `src/support/` | Text, name, file and message helpers, path patterns, the configuration |
| `tests/run.sh` | Tests |
| `tests/unit/` | Unit tests: a package that depends on Supax itself |
| `tools/` | Installers (`install.sh`, `install.ps1`) |

## Install

```sh
tools/install.sh ../sultanc      # after building the compiler in ../sultanc
```

On Windows (PowerShell; not yet tested on a Windows machine):

```powershell
powershell -ExecutionPolicy Bypass -File tools\install.ps1 -Checkout ..\sultanc
```

It installs into `%USERPROFILE%\.supax` and adds `.supax\bin` to the user `PATH` (`-NoModifyPath` skips that).

The script installs `sultanc` and `supax` into `~/.supax/bin` and the standard library into `~/.supax/lib/sultanc/library`, and adds `~/.supax/bin` to `PATH` in your shell profiles (`~/.zshenv`, `~/.profile`, `~/.bashrc`), so a new terminal is all you need. Pass `--no-modify-path` to skip that. Supax looks for the compiler in this order: `SULTANC`, next to Supax itself, `~/.supax/bin`, then `PATH`.

## Build and test

```sh
supax build --release
SULTANC=sultanc SUPAX=supax bash tests/run.sh
```

Supax needs `git` in `PATH` and a SultanC whose standard library is a workspace of packages (`library/core`, `library/alloc`, `library/std` and the rest), or a newer one, from `SULTANC` or from `PATH`.

An earlier Supax builds this one, as it builds any project: it fetches the packages `Supax.lock` pins and keeps them in its cache. SultanC's archives have one beside the compiler, and a SultanC checkout has the released one in `build/packages/supax` after its build. The installers use that one unless `SUPAX` names another.
