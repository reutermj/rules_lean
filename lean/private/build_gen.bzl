"""Generates `lean_module` BUILD files for fetched Lean sources inside a repository rule.

The repository-rule counterpart of the Gazelle extension: both use the header parser generated
from lean/private/header/spec.json, and both list imports by keyword (`deps`, `public_deps`,
`meta_deps`, `all_deps`).
"""

load("//lean/private/header:header.bzl", "parse_header")

_FLAG_ATTRS = {"all": "all_deps", "meta": "meta_deps", "public": "public_deps"}

def _walk_lean_files(rctx, root):
    """Returns the repository-relative paths of all `.lean` files below `root`, sorted."""

    # Starlark has no recursion or while loops, so walk with a bounded worklist.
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
                files.append(str(child)[len(str(rctx.path("."))) + 1:])
    fail("directory tree below %s is too large" % root)

def _label_sort_key(label):
    # Like buildifier's `deps` order: same package, same repository, other repositories.
    if label.startswith(":"):
        return "0" + label
    if label.startswith("//"):
        return "1" + label
    return "2" + label

def generate_lean_build_files(rctx, source_root, module_prefixes, kind, load_statement, prelude = {}, extra_attrs = ""):
    """Writes a BUILD.bazel with one target per module into every directory holding modules.

    Args:
      rctx: The repository context.
      source_root: Directory that module names are relative to, e.g. "src".
      module_prefixes: Root module names whose files to include: `<root>/<Prefix>.lean` and every
        file under `<root>/<Prefix>/`.
      kind: Rule (or macro) to generate, e.g. "lean_module".
      load_statement: `load` statement making `kind` available.
      prelude: {repository-relative directory: BUILD content} written before the generated rules
        of that directory, for hand-written rules. It must contain `load` itself.
      extra_attrs: Attribute lines (each `    name = value,\\n`) added to every generated rule.

    Returns:
      {module name: label} of every generated module.
    """
    files = []
    for prefix in module_prefixes:
        root_file = "%s/%s.lean" % (source_root, prefix)
        if rctx.path(root_file).exists:
            files.append(root_file)
        if rctx.path("%s/%s" % (source_root, prefix)).exists:
            files.extend(_walk_lean_files(rctx, "%s/%s" % (source_root, prefix)))

    modules = {}
    entries = []
    for path in files:
        package, _, basename = path.rpartition("/")
        name = basename[:-len(".lean")]
        module = path[len(source_root) + 1:-len(".lean")].replace("/", ".")
        modules[module] = "//%s:%s" % (package, name)
        entries.append((package, name, basename, module, parse_header(rctx.read(path))))

    by_package = {}
    for package, name, basename, module, header in entries:
        lists = {"all_deps": [], "deps": [], "meta_deps": [], "public_deps": []}
        for imported, flags in header.imports.items():
            label = modules.get(imported)
            if not label:
                fail("%s: cannot resolve import %s" % (module, imported))
            if label.startswith("//%s:" % package):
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
        by_package.setdefault(package, []).append("\n".join(rule) + "\n" + extra_attrs + ")\n")

    for package, rules in by_package.items():
        head = prelude.get(package, load_statement + "\n")
        rctx.file(package + "/BUILD.bazel", head + "\n" + "\n".join(rules))
    return modules
