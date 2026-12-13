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
for name, m in sorted((r.get("interactions") or {}).items()):
    if isinstance(m, dict):
        print("   %-22s sync %7.1f  frame %7.1f  done %8s  max_frame %7.1f  slow %3d" % (
            name, m.get("sync_ms", 0), m.get("frame_ms", 0),
            "%.1f" % m["done_ms"] if "done_ms" in m else "-", m.get("max_frame_ms", 0), m.get("slow_frames", 0)))
    else:
        print("  ", name, m)
