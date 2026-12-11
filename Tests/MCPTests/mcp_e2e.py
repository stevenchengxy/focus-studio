#!/usr/bin/env python3
"""End to end through the real pieces: this script is the MCP client (using
Codex's client name), the real focus-studio-mcp binary is the server it
starts over stdio, and Focus Studio's real ControlServer, AutomationBridge
and StudioModel answer on the control socket. The regression harness
(Tests/FocusStudioAppRegression/MCPEndToEndRegression.swift) hosts the app
side on a temporary library and socket, with an approver that allows the
client, and runs this script; nothing real is touched.

usage: mcp_e2e.py HELPER --socket SOCKET --cwd FOLDER --fixture v1-tools.txt

FOLDER is the client's working directory: it holds clip.mp4, which is
imported by a relative path, and receives out/e2e.mp4. The helper runs with
FOCUS_STUDIO_CONTROL_SOCKET=SOCKET and FOCUS_STUDIO_MCP_NO_LAUNCH=1.

Sequence: initialize, tools/list, get_status, import_video, get_project,
add_zoom, update_settings, trim_clip to a working copy, resolve_timeline_frame,
capture_frame (with an inline image), export_project (with progress),
rename_project, delete_project, list_projects, end of input. Prints one
PASS line with the project id, which the host checks against the library.
"""
import argparse
import base64
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mcp_client import Failure, Helper, check, result_text  # noqa: E402

CLIENT = {"name": "codex-mcp-client", "version": "0.0.0-e2e"}


def call(helper, name, arguments, token=None, timeout=120):
    params = {"name": name, "arguments": arguments}
    if token is not None:
        params["_meta"] = {"progressToken": token}
    reply = helper.call("tools/call", params, timeout=timeout)
    result = reply.get("result")
    check(isinstance(result, dict), f"{name}: {reply}")
    check(result.get("isError") is False, f"{name} failed: {result_text(reply)}")
    data = result.get("structuredContent")
    check(isinstance(data, dict), f"{name} has structured content: {reply}")
    return data, result_text(reply)


def progress_for(helper, token):
    return [n["params"] for n in helper.notifications
            if n.get("method") == "notifications/progress" and n["params"].get("progressToken") == token]


def trim_and_preview(helper, project_id):
    source, _ = call(helper, "get_timeline", {"project_id": project_id})
    clip, = source["clips"]
    edited, _ = call(helper, "trim_clip", {"project_id": project_id, "clip_id": clip["id"],
                                           "source_start": 0.25, "source_end": 1.25})
    copy_id = edited["project_id"]
    check(edited["created_copy"] and edited["source_project_id"] == project_id and copy_id != project_id,
          "the first video edit returns a separate project")
    original, _ = call(helper, "get_timeline", {"project_id": project_id})
    check(original == source, "trimming preserved the source timeline")
    frame, _ = call(helper, "resolve_timeline_frame", {"project_id": copy_id, "frame_index": 12})
    check(frame["frame_count"] == 24 and frame["frame_rate"] == 24 and frame["source_time_seconds"] == 0.75,
          f"frame 12 resolves to the edited clip's source time: {frame}")
    reply = helper.call("tools/call", {"name": "capture_frame", "arguments": {
        "project_id": copy_id, "time": frame["time_seconds"], "exact_frame": True, "width": 640,
    }}, timeout=60)
    result = reply.get("result", {})
    check(result.get("isError") is False, f"capture_frame: {result_text(reply)}")
    # Image results put metadata in a JSON text block so Codex receives both
    # the image and its frame receipt. Other tool calls use structuredContent.
    blocks = result["content"]
    check(blocks[-1].get("type") == "text", "the frame receipt follows the preview")
    preview = json.loads(blocks[-1]["text"])
    check(preview["project_id"] == copy_id and preview["frame_index"] == frame["frame_index"]
          and preview["frame_matches_request"] and preview["width"] == 640, f"preview frame: {preview}")
    images = [block for block in blocks if block.get("type") == "image"]
    check(len(images) == 1 and images[0].get("mimeType") == "image/jpeg", "preview includes one inline JPEG")
    jpeg = base64.b64decode(images[0]["data"], validate=True)
    check(jpeg.startswith(b"\xff\xd8\xff") and jpeg.endswith(b"\xff\xd9"), "the inline JPEG is complete")
    return copy_id


def run(options):
    with open(options.fixture, encoding="utf-8") as file:
        names = [line.strip() for line in file if line.strip() and not line.startswith("#")]
    helper = Helper(options.helper, cwd=options.cwd, env={
        "FOCUS_STUDIO_CONTROL_SOCKET": options.socket,
        "FOCUS_STUDIO_MCP_NO_LAUNCH": "1",
    })
    initialized = helper.initialize(client_info=CLIENT)
    check(initialized.get("result", {}).get("serverInfo", {}).get("name") == "focus-studio", f"initialize: {initialized}")

    tools = helper.call("tools/list").get("result", {}).get("tools", [])
    check([tool["name"] for tool in tools] == names, f"tools/list: {[tool['name'] for tool in tools]}")

    status, _ = call(helper, "get_status", {})
    check(status.get("library_count") == 0 and status.get("recording", {}).get("state") == "idle" and status.get("open_project_id") is None,
          f"get_status of an empty library: {status}")
    for name, args in [
        ("prepare_demo_page", {"url": "file:///unopenable"}),
        ("pause_recording", {"recording_id": "00000000-0000-4000-8000-000000000001"}),
        ("resume_recording", {"recording_id": "00000000-0000-4000-8000-000000000001"}),
    ]:
        reply = helper.call("tools/call", {"name": name, "arguments": args})
        check(reply.get("result", {}).get("isError") is True and result_text(reply),
              f"{name} must reject the inapplicable request")
    status, _ = call(helper, "get_status", {})
    check(status["recording"]["state"] == "idle", "failed requests leave recording idle")

    # A relative path resolves against the client's working directory.
    imported, text = call(helper, "import_video", {"path": "clip.mp4", "title": "E2E clip"}, token="import")
    project_id = imported.get("project_id")
    check(isinstance(project_id, str) and len(project_id) == 36, f"import_video returns the project id: {imported}")

    project, _ = call(helper, "get_project", {"project_id": project_id})
    check(project.get("title") == "E2E clip" and abs(project.get("duration", 0) - 2) < 0.3, f"get_project: {project}")

    zoom, _ = call(helper, "add_zoom", {"project_id": project_id, "start": 0.2, "end": 1.2, "x": 0.25, "y": 0.75, "scale": 1.8})
    check(zoom.get("zoom_count") == 1, f"add_zoom: {zoom}")

    no_selection, _ = call(helper, "get_project", {"project_id": project_id})
    check(no_selection["selected_zoom_id"] is None and no_selection["selected_zoom"] is None,
          "the first cue exists without an editor selection")
    call(helper, "add_zoom", {"project_id": project_id, "start": 1.3, "end": 1.8, "x": 0.55, "y": 0.5, "scale": 2})
    # The host simulates a user clicking the later cue when this call presents the editor.
    settings, _ = call(helper, "update_settings", {
        "project_id": project_id, "padding": 24, "cornerRadius": 12, "frameRate": 24, "zoomFollowSpeed": 0.5,
    })
    after, _ = call(helper, "get_project", {"project_id": project_id})
    first, second = after["zooms"]
    check(first.get("start") == 0.2 and first.get("end") == 1.2 and first.get("x") == 0.25,
          f"the zoom is in the project: {first}")
    look = after.get("look", {})
    check(look.get("zoomFollowSpeed") == 0.5 and look.get("zoomFollowsCursor") == project["look"]["zoomFollowsCursor"],
          f"the camera speed changes independently of follow strength: {look}")
    check(look.get("padding") == 24 and look.get("cornerRadius") == 12 and after.get("frame_rate") == 24,
          f"the settings are in the project: {look}, {after.get('frame_rate')} fps (update said {settings.get('changes')})")
    check(after["selected_zoom_id"] == second["id"] and after["selected_zoom"] == second,
          "get_project reports the later cue selected in the timeline")
    target = {"project_id": project_id, "zoom_id": after["selected_zoom_id"]}
    check(first["inherits_follow_speed"] and second["inherits_follow_speed"], "new zooms inherit project speed")
    call(helper, "update_zoom", {**target, "follow_speed": 0.25})
    custom, _ = call(helper, "get_project", {"project_id": project_id})
    check(custom["zooms"][0] == first and custom["look"]["zoomFollowSpeed"] == 0.5
          and custom["zooms"][1]["follow_speed"] == 0.25 and not custom["zooms"][1]["inherits_follow_speed"],
          "overriding the second zoom preserves its neighbour and the project speed")
    check(custom["selected_zoom_id"] == target["zoom_id"] and custom["selected_zoom"] == custom["zooms"][1],
          "the selected cue remains selected and reports its edited speed")
    call(helper, "update_zoom", {**target, "inherit_follow_speed": True})
    reset, _ = call(helper, "get_project", {"project_id": project_id})
    check(reset["zooms"] == [first, second], "clearing the override restores both zooms to their initial settings")

    copy_id = trim_and_preview(helper, project_id)
    started = time.monotonic()
    exported, _ = call(helper, "export_project", {"project_id": copy_id, "path": "out/e2e.mp4", "width": 1280}, token="export")
    output = os.path.join(os.path.realpath(options.cwd), "out", "e2e.mp4")
    check(os.path.realpath(exported.get("path", "")) == output, f"export_project writes into the working directory: {exported}")
    check(os.path.getsize(output) > 1000, f"the MP4 exists: {output}")
    with open(output, "rb") as file:
        check(file.read(12)[4:8] == b"ftyp", "the export is an MP4")
    values = [update["progress"] for update in progress_for(helper, "export")]
    check(len(values) >= 2 and all(a < b for a, b in zip(values, values[1:])), f"export progress increases: {values}")
    export_seconds = time.monotonic() - started
    removed_copy, _ = call(helper, "delete_project", {"project_id": copy_id})
    check(removed_copy["moved_to_trash"], "the edited copy went to the test Trash")

    renamed, _ = call(helper, "rename_project", {"project_id": project_id, "title": "E2E renamed"})
    check(renamed.get("title") == "E2E renamed", f"rename_project: {renamed}")
    listed, _ = call(helper, "list_projects", {})
    check([entry.get("title") for entry in listed.get("projects", [])] == ["E2E renamed"], f"list_projects after the rename: {listed}")

    deleted, text = call(helper, "delete_project", {"project_id": project_id})
    check(deleted.get("moved_to_trash") is True and "Trash" in text, f"delete_project: {deleted}")
    emptied, _ = call(helper, "list_projects", {})
    check(emptied.get("projects") == [], f"the library is empty again: {emptied}")

    helper.finish()
    return project_id, export_seconds, len(values)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("helper")
    parser.add_argument("--socket", required=True)
    parser.add_argument("--cwd", required=True)
    parser.add_argument("--fixture", required=True)
    options = parser.parse_args()
    options.helper = os.path.abspath(options.helper)
    try:
        project_id, export_seconds, progress_count = run(options)
    except (Failure, OSError, KeyError, ValueError) as error:
        print(f"mcp_e2e.py: FAIL: {error}", file=sys.stderr)
        sys.exit(1)
    print(f"mcp_e2e.py: PASS project {project_id} (initialize, tools/list, get_status, import_video by a relative path, get_project, "
          f"selected zoom editing, update_settings, trim_clip to a separate project, exact inline frame preview, export_project to out/e2e.mp4 in {export_seconds:.1f} s with {progress_count} progress "
          f"notifications, rename_project, list_projects, delete_project to the Trash, exit at end of input)")


if __name__ == "__main__":
    main()
