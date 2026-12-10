"""JARVIS Evolution Lab - restricted skill runner.

Invoked as:  python -I -S -B sandbox_runner.py   (JSON payload on stdin)
Payload:     {"code": str, "input": any, "permissions": [str], "temp": str, "nonce": str}
Output:      last stdout line = NONCE + JSON {"ok": bool, "output": any, "error": str|None, "violation": str|None}

Containment layers:
 1. Static AST check: only allow-listed imports; no dunder attribute access beyond a few safe names.
 2. PEP 578 audit hook (cannot be removed once installed) that denies file, network, process,
    ctypes, frame/GC introspection and dynamic code events not covered by the skill's permissions.
 3. Process isolation by the caller: fresh interpreter (-I -S), empty environment, temp cwd,
    wall-clock timeout; RLIMIT_AS memory cap on POSIX.
"""
import sys, json, io, ast

ALLOWED_MODULES = {
    "math", "re", "json", "datetime", "unicodedata", "itertools", "functools", "collections",
    "statistics", "string", "decimal", "fractions", "calendar", "difflib", "heapq", "bisect", "textwrap",
}
NETWORK_MODULES = {"urllib", "urllib.request", "urllib.parse", "http", "http.client", "ssl", "socket"}
SAFE_DUNDERS = {"__init__", "__name__", "__len__", "__eq__", "__lt__", "__repr__", "__str__", "__iter__", "__next__", "__dict__"}


def emit(nonce, real_stdout, **kw):
    real_stdout.write("\n" + nonce + json.dumps({"ok": False, "output": None, "error": None, "violation": None, **kw}) + "\n")
    real_stdout.flush()


def static_check(code, permissions):
    tree = ast.parse(code, mode="exec")
    allowed = set(ALLOWED_MODULES)
    if "network:wikidata" in permissions:
        allowed |= NETWORK_MODULES
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for a in node.names:
                if a.name not in allowed:
                    return "import of '%s' is not permitted" % a.name
        elif isinstance(node, ast.ImportFrom):
            if (node.module or "") not in allowed:
                return "import from '%s' is not permitted" % node.module
        elif isinstance(node, ast.Attribute) and node.attr.startswith("__") and node.attr not in SAFE_DUNDERS:
            return "access to '%s' is not permitted" % node.attr
        elif isinstance(node, ast.Name) and node.id in {"eval", "exec", "compile", "open", "__import__", "globals", "breakpoint", "vars", "getattr", "setattr", "delattr"}:
            return "use of '%s' is not permitted" % node.id
    if not any(isinstance(n, ast.FunctionDef) and n.name == "run" for n in tree.body):
        return "skill must define run(input)"
    return None


def main():
    real_stdout = sys.stdout
    payload = json.loads(sys.stdin.read())
    nonce = payload.get("nonce", "")
    code = payload["code"]
    permissions = set(payload.get("permissions") or [])
    allowed_files = set(payload.get("allowed_files") or [])

    violation = static_check(code, permissions)
    if violation:
        emit(nonce, real_stdout, error="Static analysis rejected the skill: " + violation, violation=violation)
        return

    try:
        import resource  # POSIX only
        resource.setrlimit(resource.RLIMIT_AS, (512 * 1024 * 1024, 512 * 1024 * 1024))
    except Exception:
        pass

    # Pre-import the allow-list so the skill's imports are satisfied from sys.modules.
    for m in ALLOWED_MODULES:
        __import__(m)
    if "network:wikidata" in permissions:
        for m in ("urllib.request", "urllib.parse", "http.client", "ssl", "socket"):
            __import__(m)

    state = {"armed": False}
    allowed_imports = ALLOWED_MODULES | (NETWORK_MODULES if "network:wikidata" in permissions else set())

    def hook(event, args):
        if not state["armed"]:
            return
        if event == "open":
            path, mode = str(args[0]), str(args[1] or "r")
            if "read_input_files" in permissions and path in allowed_files and all(c not in mode for c in "wax+"):
                return
            raise PermissionError("sandbox: file access denied (%s)" % path)
        if event == "import":
            if args[0].split(".")[0] not in {m.split(".")[0] for m in allowed_imports}:
                raise PermissionError("sandbox: import denied (%s)" % args[0])
            return
        if event.startswith("socket.") or event in ("urllib.Request",):
            if "network:wikidata" not in permissions:
                raise PermissionError("sandbox: network access denied")
            if event == "socket.getaddrinfo" and str(args[0]) not in ("www.wikidata.org", "query.wikidata.org"):
                raise PermissionError("sandbox: host not permitted (%s)" % args[0])
            return
        blocked_prefixes = ("subprocess.", "os.", "shutil.", "ctypes.", "winreg.", "msvcrt.", "_winapi.", "gc.", "pickle.", "marshal.", "sys._getframe", "sys.settrace", "sys.setprofile", "code.", "compile", "exec", "builtins.input", "cpython.")
        if event.startswith(blocked_prefixes) or event in ("open", "fcntl.ioctl", "mmap.__new__", "tempfile.mkstemp", "tempfile.mkdtemp"):
            raise PermissionError("sandbox: operation denied (%s)" % event)

    namespace = {"__name__": "skill", "__builtins__": __builtins__}
    compiled = compile(code, "<skill>", "exec")
    sys.addaudithook(hook)
    buf = io.StringIO()
    sys.stdout = buf
    try:
        exec(compiled, namespace)          # define functions before arming (exec of the module body)
        run = namespace["run"]
        state["armed"] = True
        out = run(payload.get("input"))
        state["armed"] = False
        sys.stdout = real_stdout
        json.dumps(out)  # must be JSON serialisable
        emit(nonce, real_stdout, ok=True, output=out)
    except PermissionError as e:
        state["armed"] = False
        sys.stdout = real_stdout
        emit(nonce, real_stdout, error=str(e), violation=str(e))
    except MemoryError:
        state["armed"] = False
        sys.stdout = real_stdout
        emit(nonce, real_stdout, error="memory limit exceeded", violation="memory")
    except Exception as e:  # skill bug
        state["armed"] = False
        sys.stdout = real_stdout
        emit(nonce, real_stdout, error="%s: %s" % (type(e).__name__, e))


if __name__ == "__main__":
    main()
