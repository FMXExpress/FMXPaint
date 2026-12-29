#!/usr/bin/env python3
"""FMXPaint - a scripted stand-in for an OpenAI-compatible LLM server.

Used to check the agent end to end through a real PasClaw gateway:

    python3 tests/agent_mock_llm.py PORT LOGFILE

and a PasClaw provider such as
    {"name": "mock", "kind": "vllm", "api_base": "http://127.0.0.1:PORT",
     "model": "mock-model"}

It answers POST /v1/chat/completions (what the gateway sends to an
OpenAI-compatible provider) with tool calls that follow a fixed script,
decided from the conversation it is sent:
  1. get_document and list_objects
  2. select_object {"name": "Photo"} and effect_invert
  3. object_delete
  4. a final answer that repeats whether the delete was declined
Every request body is appended to LOGFILE as one JSON line, so a test can
check that the client's tools reached the model unchanged.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = None


def called(messages):
    names = []
    for m in messages:
        for tc in m.get("tool_calls") or []:
            names.append(tc.get("function", {}).get("name"))
    return names


def tool_outputs(messages):
    return [m.get("content") or "" for m in messages if m.get("role") == "tool"]


def calls(*items):
    out = []
    for i, (name, args) in enumerate(items):
        out.append({"id": "call_%s_%d" % (name, i), "type": "function",
                    "function": {"name": name, "arguments": json.dumps(args)}})
    return out


def reply(body):
    msgs = body.get("messages", [])
    done = called(msgs)
    tool_names = [t.get("function", {}).get("name") for t in body.get("tools") or []]
    if "effect_invert" not in tool_names:
        return {"role": "assistant", "content": "I was not given FMXPaint's tools."}, "stop"
    if "get_document" not in done:
        return {"role": "assistant", "content": "Let me look at the image.",
                "tool_calls": calls(("get_document", {}), ("list_objects", {}))}, "tool_calls"
    if "effect_invert" not in done:
        return {"role": "assistant", "content": None,
                "tool_calls": calls(("select_object", {"name": "Photo"}),
                                    ("effect_invert", {}))}, "tool_calls"
    if "object_delete" not in done:
        return {"role": "assistant", "content": None,
                "tool_calls": calls(("select_object", {"name": "Sky"}),
                                    ("object_delete", {}))}, "tool_calls"
    last = tool_outputs(msgs)[-1] if tool_outputs(msgs) else ""
    if "declined" in last:
        text = "I inverted the photo. You declined deleting the Sky object, so it is still there."
    else:
        text = "I inverted the photo and deleted the Sky object."
    return {"role": "assistant", "content": text}, "stop"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def send_json(self, code, obj):
        data = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.rstrip("/").endswith("/models"):
            self.send_json(200, {"object": "list", "data": [{"id": "mock-model", "object": "model"}]})
        else:
            self.send_json(404, {"error": {"message": "not found"}})

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n)
        try:
            body = json.loads(raw.decode("utf-8"))
        except ValueError:
            self.send_json(400, {"error": {"message": "bad json"}})
            return
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps({"path": self.path, "body": body}) + "\n")
        if not self.path.endswith("/chat/completions"):
            self.send_json(404, {"error": {"message": "unknown route " + self.path}})
            return
        if body.get("stream"):
            self.send_json(400, {"error": {"message": "this mock does not stream"}})
            return
        msg, finish = reply(body)
        self.send_json(200, {
            "id": "chatcmpl-mock", "object": "chat.completion", "created": 1,
            "model": body.get("model", "mock-model"),
            "choices": [{"index": 0, "message": msg, "finish_reason": finish}],
            "usage": {"prompt_tokens": 100, "completion_tokens": 20, "total_tokens": 120}})


def main():
    global LOG
    port = int(sys.argv[1])
    LOG = sys.argv[2]
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()


if __name__ == "__main__":
    main()
