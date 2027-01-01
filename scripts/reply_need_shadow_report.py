#!/usr/bin/env python3
"""Compare the reply-need shadow judgements with the shipped rule and with later replies."""
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "~/.config/lark-predict/reply-need-shadow.jsonl").expanduser()
threshold = float(sys.argv[2]) if len(sys.argv) > 2 else 0.2
judged, replied = {}, {}
for line in path.read_text().splitlines():
    record = json.loads(line)
    (judged if record["kind"] == "judgement" else replied)[record["messageId"]] = record


def outcome(message_id):
    reply = replied.get(message_id)
    if reply is None:
        return "no reply seen"
    return "closer reply" if reply.get("replyWasCloser") else "real reply"


table = {}
for message_id, record in judged.items():
    model_skips = record["needsReplyProbability"] < threshold
    key = (record["ruleSkippedText"], model_skips, outcome(message_id))
    table[key] = table.get(key, 0) + 1
print(f"{len(judged)} judged, threshold {threshold}")
print("rule_skips  model_skips  outcome         count")
for (rule, model, result), count in sorted(table.items()):
    print(f"{rule!s:<11} {model!s:<12} {result:<15} {count}")
