import json, sys
proj, bg, path = sys.argv[1:4]
try:
    r = json.load(open(path))
except Exception as e:
    print(proj, bg, "no result:", e); sys.exit()
print("==", proj, bg, "| error:", r.get("error"), "| idle cpu %.1f%%" % (r.get("idle") or {}).get("cpu_percent", -1))
for pane, m in sorted((r.get("raster") or {}).items()):
    print("   raster %-6s first %6.1f ms  p50 %6.2f ms  max %6.2f ms  %s px" % (
        pane, m.get("first_ms", -1), m.get("ms_p50", -1), m.get("ms_max", -1), m.get("pixels", "?")))
for k in ("scroll_editor", "scroll_pdf", "wheel_editor", "wheel_pdf", "divider", "typing"):
    t = r.get(k)
    while isinstance(t, dict) and "fps" not in t and t:
        t = next((v for v in t.values() if isinstance(v, dict)), None)
    if not isinstance(t, dict): continue
    print("   %-13s %5.1f fps  dropped %3d  work p50 %5.2f p95 %5.2f max %6.1f ms  cpu %5.1f%%  gpu %5.1f%%" % (
        k, t.get("fps", 0), t.get("dropped_frames", 0), t.get("work_ms_p50", 0), t.get("work_ms_p95", 0),
        t.get("work_ms_max", 0), t.get("cpu_percent", 0), t.get("gpu_percent", -1)))
for name, m in sorted((r.get("interactions") or {}).items()):
    if isinstance(m, dict) and name.startswith("view_"):
        print("   %-22s sync %7.1f  frame %7.1f  max_frame %7.1f  slow %3d" % (
            name, m.get("sync_ms", 0), m.get("frame_ms", 0), m.get("max_frame_ms", 0), m.get("slow_frames", 0)))
