#!/usr/bin/env python3
"""Exercise the bundled native worker's streaming/tool IPC with synthetic OST records."""
import argparse
import base64
import json
import os
import pathlib
import selectors
import subprocess
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
WORKER = ROOT / "OSTTracker/build/Build/Products/Release/OSTTracker.app/Contents/MacOS/OSTAssistantWorker"
MODEL = pathlib.Path.home() / "Library/Application Support/OSTTracker/Models/Qwen3.5-9B-4bit"
SCHEMA = [{"type": "function", "function": {"name": "query_library", "description": "Read OST records. Find an OST using roster, then get all individual votes using ratings and its id.", "parameters": {"type": "object", "properties": {"kind": {"type": "string", "enum": ["roster", "ratings"]}, "query": {"type": "string"}, "id": {"type": "integer"}}, "required": ["kind"]}}}]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", choices=["9b", "4b"], default="9b")
    parser.add_argument("--write-proposal", action="store_true")
    args = parser.parse_args()
    model = MODEL if args.model == "9b" else MODEL.parent / "Qwen3.5-4B-4bit"
    schema = SCHEMA
    if args.write_proposal:
        schema = [{"type": "function", "function": {"name": "propose_change", "description": "Stage a rating change for user confirmation. This does not save anything.", "parameters": {"type": "object", "properties": {"action": {"type": "string", "enum": ["rate"]}, "ostID": {"type": "integer"}, "personID": {"type": "integer"}, "title": {"type": "string"}, "source": {"type": "string"}, "score": {"type": "number"}}, "required": ["action", "ostID", "personID", "title", "source", "score"]}}}]
    log = (ROOT / "local/assistant-worker-smoke.log").open("w")
    process = subprocess.Popen([str(WORKER)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log, bufsize=0)
    calls = []
    text = ""
    result = None
    def send(value):
        process.stdin.write((json.dumps(value) + "\n").encode())
        process.stdin.flush()
    try:
        send({"action": "generate", "directory": model.as_uri() + "/", "key": "worker-smoke", "instructions": "You are an OST assistant. Use the supplied tools for facts or changes. Changes only stage a proposal and must be approved in the app; never claim a pending proposal was applied.", "history": [], "question": "Prepare a rating change: action rate, OST id 41, person id 2, score 9.5, title and source empty. Use propose_change and do not claim it was saved." if args.write_proposal else "Find Moon Harbor and tell me who gave each individual score.", "toolSchema": base64.b64encode(json.dumps(schema).encode()).decode()})
        selector = selectors.DefaultSelector()
        selector.register(process.stdout, selectors.EVENT_READ)
        pending = b""
        deadline = time.monotonic() + 180
        while result is None and time.monotonic() < deadline:
            for key, _ in selector.select(timeout=1):
                chunk = os.read(key.fd, 65536)
                if not chunk:
                    raise RuntimeError(f"Worker disconnected (status {process.poll()})")
                pending += chunk
                while b"\n" in pending:
                    line, pending = pending.split(b"\n", 1)
                    event = json.loads(line)
                    if event["event"] == "tool":
                        arguments = json.loads(base64.b64decode(event["arguments"]))
                        calls.append({"name": event["name"], **arguments})
                        if event["name"] == "propose_change":
                            assert arguments["action"] == "rate" and arguments["ostID"] == 41 and arguments["personID"] == 2 and arguments["score"] == 9.5
                            value = {"status": "awaiting_confirmation", "proposalID": "fixture-proposal", "applied": False, "summary": "Set person 2’s rating for OST 41 to 9.5 after approval."}
                        elif arguments["kind"] == "roster":
                            value = {"rows": [{"ostID": 41, "title": "Moon Harbor"}], "total": 1, "nextOffset": None}
                        elif arguments["kind"] == "ratings":
                            value = {"rows": [{"title": "Moon Harbor", "rater": "Ada", "score": 9}, {"title": "Moon Harbor", "rater": "Ben", "score": 8}], "total": 2, "nextOffset": None}
                        else:
                            value = {"error": "Unknown query kind"}
                        send({"action": "toolResult", "result": json.dumps(value)})
                    elif event["event"] == "text":
                        text = event["text"]
                    elif event["event"] == "error":
                        raise RuntimeError(event["text"])
                    elif event["event"] == "done":
                        result = {"toolCalls": calls, "response": text, "metrics": event["metrics"]}
            if process.poll() is not None:
                raise RuntimeError(f"Worker exited with status {process.returncode}")
        if result is None:
            raise TimeoutError("Worker did not complete within 180 seconds")
        if args.write_proposal:
            assert any(call["name"] == "propose_change" for call in calls), result
            assert any(word in text.lower() for word in ("approv", "confirm", "review")), result
        else:
            assert any(call.get("kind") == "ratings" for call in calls), result
            assert all(word in text for word in ("Ada", "Ben", "9", "8")), result
        path = ROOT / f"local/assistant-worker-{args.model}-{'proposal' if args.write_proposal else 'read'}.json"
        path.write_text(json.dumps(result, indent=2) + "\n")
        print(json.dumps(result, indent=2))
    finally:
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
        log.close()


if __name__ == "__main__":
    main()
