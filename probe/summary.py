import json, sys
c, proj, bg, path = sys.argv[1:5]
try:
    r = json.load(open(path))
except Exception as e:
    print(c, proj, bg, "no result:", e); sys.exit()
def timing(d):
    if isinstance(d, dict):
        if "fps" in d: return d
        for v in d.values():
            t = timing(v)
            if t: return t
    return None
out = []
for k in ("typing", "scroll_editor", "wheel_editor"):
    t = timing(r.get(k)) or {}
    out.append("%s %.1f fps (work p50 %.1f, p95 %.1f ms)" % (k, t.get("fps", 0), t.get("work_ms_p50", 0), t.get("work_ms_p95", 0)))
print(c, proj, bg, "|", " | ".join(out), "| error:", r.get("error"))
