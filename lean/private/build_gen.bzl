"""Generates `lean_module` BUILD files for fetched Lean sources inside a repository rule.

The repository-rule counterpart of the Gazelle extension: both use the header parser generated
from lean/private/header/spec.json, and both list imports by keyword (`deps`, `public_deps`,
`meta_deps`, `all_deps`).
"""

load("//lean/private/header:header.bzl", "parse_header")

_FLAG_ATTRS = {"all": "all_deps", "meta": "meta_deps", "public": "public_deps"}

def _join(*parts):
    return "/".join([p for p in parts if p])

def _walk_lean_files(rctx, root):
    """Returns the repository-relative paths of all `.lean` files below `root`, sorted."""

    # Starlark has no recursion or while loops, so walk with a bounded worklist.
    repo_root = str(rctx.path("."))
    files = []
    pending = [rctx.path(root)]
    for _ in range(1000000):
        if not pending:
            return sorted(files)
        directory = pending.pop()
        for child in directory.readdir():
            if child.is_dir:
                pending.append(child)
            elif child.basename.endswith(".lean"):
                files.append(str(child)[len(repo_root) + 1:])
    fail("directory tree below %s is too large" % root)

def _label_sort_key(label):
    # Like buildifier's `deps` order: same package, same repository, other repositories.
    if label.startswith(":"):
        return "0" + label
    if label.startswith("//"):
        return "1" + label
    return "2" + label

def generate_lean_build_files(
        rctx,
        source_root,
        module_prefixes,
        kind,
        load_statement,
        prelude = {},
        external = {},
        module_aliases = False):
    """Writes a BUILD.bazel with one target per module into every directory holding modules.

    Args:
      rctx: The repository context.
      source_root: Directory that module names are relative to, e.g. "src", or "" for the
        repository root.
      module_prefixes: {root module name: attribute lines} for the modules to include:
        `<root>/<Prefix>.lean` and every file under `<root>/<Prefix>/`. The attribute lines (each
        `    name = value,\\n`) are added to every generated rule under that prefix.
      kind: Rule (or macro) to generate, e.g. "lean_module".
      load_statement: `load` statement making `kind` available.
      prelude: {repository-relative directory: BUILD content} written before the generated rules
        of that directory, for hand-written rules. It must contain `load` itself.
      external: {root module name: label prefix} for imports of modules outside these sources,
        e.g. {"Init": "@rules_lean//lean/stdlib:"}; the module name is appended.
      module_aliases: Also add an alias named after each module to the root package, e.g.
        `//:Batteries.Data.List.Basic`, so other repositories need not know the layout.

    Returns:
      {module name: label} of every generated module.
    """
    files = []
    for prefix, attrs in module_prefixes.items():
        root_file = _join(source_root, prefix + ".lean")
        if rctx.path(root_file).exists:
            files.append((root_file, attrs))
        if rctx.path(_join(source_root, prefix)).exists:
            files.extend([(f, attrs) for f in _walk_lean_files(rctx, _join(source_root, prefix))])

    modules = {}
    entries = []
    for path, attrs in files:
        package, _, basename = path.rpartition("/")
        name = basename[:-len(".lean")]
        module = path[len(source_root) + 1 if source_root else 0:-len(".lean")].replace("/", ".")
        modules[module] = "//%s:%s" % (package, name)
        entries.append((package, name, basename, module, attrs, parse_header(rctx.read(path))))

    by_package = {}
    for package, name, basename, module, attrs, header in entries:
        lists = {"all_deps": [], "deps": [], "meta_deps": [], "public_deps": []}
        for imported, flags in header.imports.items():
            label = modules.get(imported)
            if not label:
                root = imported.split(".")[0]
                if root not in external:
                    fail("%s: cannot resolve import %s; its package is not among the known ones (%s)" % (
                        module,
                        imported,
                        ", ".join(sorted(module_prefixes.keys() + external.keys())),
                    ))
                label = external[root] + imported
            elif label.startswith("//%s:" % package):
                label = label[len("//" + package):]
            if not flags:
                lists["deps"].append(label)
            for flag in flags.split(" ") if flags else []:
                lists[_FLAG_ATTRS[flag]].append(label)
        rule = [kind + "(", '    name = "%s",' % name, '    src = "%s",' % basename]
        for attr in ["all_deps", "deps", "meta_deps", "public_deps"]:
            if lists[attr]:
                rule.append("    %s = %s," % (attr, json.encode(sorted(lists[attr], key = _label_sort_key))))
        if not header.is_module:
            rule.append("    is_module = False,")
        rule.append('    module = "%s",' % module)
        by_package.setdefault(package, []).append("\n".join(rule) + "\n" + attrs + ")\n")

    if module_aliases:
        root_rules = by_package.setdefault("", [])
        for module, label in sorted(modules.items()):
            if label != "//:" + module:
                root_rules.append('alias(\n    name = "%s",\n    actual = "%s",\n    visibility = ["//visibility:public"],\n)\n' % (module, label))

    for package, rules in by_package.items():
        head = prelude.get(package, load_statement + "\n")
        rctx.file(_join(package, "BUILD.bazel"), head + "\n" + "\n".join(rules))
    return modules
