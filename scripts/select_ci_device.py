#!/usr/bin/env python3
"""Select an existing regular iPad or iPhone simulator; fail rather than skip if none exists."""
import json,re,sys
from pathlib import Path
path,device=sys.argv[1:]
if device not in ("ipad","iphone"):raise SystemExit("Unsupported device class")
records=[]
for runtime,devices in json.loads(Path(path).read_text())["devices"].items():
    match=re.search(r"\.iOS-(\d+)-(\d+)(?:-(\d+))?$",runtime)
    if not match or int(match[1])<17:continue
    version=tuple(int(c or 0) for c in match.groups())
    for d in devices:
        name=d.get("name","")
        if not d.get("isAvailable") or d.get("state") not in ("Shutdown","Booted"):continue
        if device=="ipad" and name.startswith("iPad") and "mini" not in name.lower():
            rank=2 if "Pro" in name else 1
        elif device=="iphone" and name.startswith("iPhone") and not re.search(r"\b(mini|SE)\b",name,re.I):
            rank=2 if "Pro Max" in name else 1
        else:continue
        uid=d.get("udid","")
        if re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}",uid):records.append((version,rank,name,uid))
if not records:raise SystemExit(f"No available regular {device} simulator with iOS 17+")
_,_,name,uid=max(records)
print("udid="+uid)
print("name="+name.replace("\n"," "))
