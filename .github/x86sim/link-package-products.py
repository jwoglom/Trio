#!/usr/bin/env python3
"""Test-only, for the x86sim run: Xcode links a target's packageProductDependencies even when its Link Binary
(Frameworks) phase does not list them; x86Sim's Swift Build does not. Add the missing build files to each target's
Frameworks phase in the given project.pbxproj files, in place. Prints one line per product added."""
import re, sys, hashlib

def patch(path):
    s = open(path, encoding="utf-8").read()
    linked = set(re.findall(r"productRef = ([0-9A-F]{24})", s))
    added, new_files = [], []
    for m in re.finditer(r"\n\t\t([0-9A-F]{24})(?: /\* [^*]* \*/)? = \{\n\t\t\tisa = PBXNativeTarget;\n(.*?)\n\t\t\};", s, re.S):
        body = m.group(2)
        name = (re.search(r"\n\t\t\tname = \"?([^\";]+)\"?;", "\n" + body) or [None, "?"])[1]
        deps = re.search(r"packageProductDependencies = \((.*?)\);", body, re.S)
        phases = re.search(r"buildPhases = \((.*?)\);", body, re.S)
        if not deps or not phases:
            continue
        fw = None
        for pid in re.findall(r"([0-9A-F]{24})", phases.group(1)):
            if re.search(r"\n\t\t" + pid + r"(?: /\* [^*]* \*/)? = \{\n\t\t\tisa = PBXFrameworksBuildPhase;", s):
                fw = pid
                break
        if not fw:
            continue
        for dep, dname in re.findall(r"([0-9A-F]{24}) /\* ([^*]*?) \*/", deps.group(1)):
            if dep in linked:
                continue
            bid = hashlib.sha1(f"{path}{m.group(1)}{dep}".encode()).hexdigest()[:24].upper()
            new_files.append(f"\t\t{bid} /* {dname} in Frameworks */ = {{isa = PBXBuildFile; productRef = {dep} /* {dname} */; }};\n")
            added.append((fw, bid, dname, name))
    if not added:
        return []
    s = s.replace("/* Begin PBXBuildFile section */\n", "/* Begin PBXBuildFile section */\n" + "".join(new_files), 1)
    for fw, bid, dname, _ in added:
        s = re.sub(r"(\n\t\t" + fw + r"(?: /\* [^*]* \*/)? = \{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = \d+;\n\t\t\tfiles = \(\n)",
                   lambda mm: mm.group(1) + f"\t\t\t\t{bid} /* {dname} in Frameworks */,\n", s, count=1)
    open(path, "w", encoding="utf-8").write(s)
    return [f"{path}: {t} links {d}" for _, _, d, t in added]

for p in sys.argv[1:]:
    for line in patch(p):
        print(line)
