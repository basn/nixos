"""Reproducible performance workloads, Hermes wire probes and quality fixtures."""

import hashlib
import json
import math
import statistics

from openai_wire import CheckError, integer, require, strict_json


PROTOCOL = "bandit-chat-v1"
CONTEXTS = (4096, 16384, 32768)
OUTPUT = 256
# The pinned Strata server reserves eight tokens beyond prompt + max_tokens.
# Hold the same margin in every arm.
CONTEXT_SLACK = 8
MAX_SHARED_TOKENS = 64
REPEATS = 3

INSTRUCTIONS = (
    "\nWrite a long incident report based on the records. Begin with the exact case code "
    "from the first line. Then describe each of the first thirty records in its own "
    "paragraph. Use plain text and continue until the output limit."
)


def performance_prompt(marker, records):
    states = ("steady", "recovering", "waiting", "queued", "complete", "idle")
    readings = "".join(
        f"Record {index:05d}: channel {index % 17:02d} reports {states[index % 6]} "
        f"with a reading of {(index * 37) % 991:03d} units.\n"
        for index in range(records)
    )
    return f"Case code: {marker}\n{readings}{INSTRUCTIONS}"


def text_message(text):
    return [{"role": "user", "content": text}]


def payload(messages, profile, stream, cap, *, thinking=False, seed=1):
    request = {
        "messages": messages, "stream": stream, "max_tokens": cap, "temperature": 0,
        "seed": seed, "chat_template_kwargs": {"enable_thinking": thinking},
    }
    if profile == "gemma":
        request["cache_prompt"] = False
    else:
        request["reasoning_effort"] = "low" if thinking else "none"
        request["strata_mcp"] = False
    if stream:
        request["stream_options"] = {"include_usage": True}
    return request


def observed_usage(chat, cap):
    usage = chat.usage
    require(isinstance(usage, dict), "missing observed usage")
    prompt = usage.get("prompt_tokens")
    output = usage.get("completion_tokens")
    require(integer(prompt, 1) and integer(output, 1) and output <= cap,
            "invalid observed prompt/output token counts")
    require(integer(usage.get("total_tokens")) and usage["total_tokens"] == prompt + output,
            "usage total does not equal prompt plus completion")
    require(chat.finish != "length" or output == cap, "length stop below requested output cap")
    return prompt, output


def positive_timing(value):
    return type(value) in (float, int) and math.isfinite(value) and value > 0


def decode_measurement(timing, output, profile):
    duration = timing.get("predicted_ms")
    count = timing.get("predicted_n")
    engine_rate = timing.get("predicted_per_second")
    if profile != "gemma":
        # Strata's request_timings() writes the API completion count under
        # predicted_n, but divides native DONE/BDONE tokens by native decode
        # time for predicted_per_second. Do not recover a count by unrounding.
        require(count is None or (integer(count, 1) and count == output),
                "Strata timing completion count differs from API usage")
        if positive_timing(duration) and positive_timing(engine_rate):
            return engine_rate, "timings.predicted_per_second", None
        return None, None, None

    if not (integer(count, 1) and positive_timing(duration)):
        return None, None, count
    rate = count * 1000 / duration
    matches = positive_timing(engine_rate) and abs(engine_rate - rate) <= 0.1
    if (engine_rate is not None and not matches) or (
        count != output and (abs(count - output) != 1 or not matches)
    ):
        return None, None, count
    return rate, "timings.predicted_n and timings.predicted_ms", count


def throughput(chat, cap, context, profile):
    prompt, output = observed_usage(chat, cap)
    timing = chat.timings or {}
    details = chat.usage.get("prompt_tokens_details")
    require(details is None or isinstance(details, dict), "invalid prompt_tokens_details")
    details = details or {}
    cache_counts = [value for value in (details.get("cached_tokens"), timing.get("cache_n"))
                    if value is not None]
    cached = cache_counts[0] if cache_counts else None
    require(all(integer(value) and value == cached and value < prompt for value in cache_counts),
            "invalid or inconsistent cache accounting")
    require(chat.finish in ("stop", "length"), "unexpected performance finish reason")
    require(chat.first_kind == "answer", "performance stream did not start with visible answer text")
    target = context - cap - CONTEXT_SLACK
    require(target - max(64, target // 50) <= prompt <= target,
            f"observed prompt {prompt} plus output {cap} and margin {CONTEXT_SLACK} "
            f"does not fit target {context}")
    if profile != "gemma" and timing.get("cache_n") is None:
        # Without engine timings the pinned server defaults usage's cache count
        # to zero; that zero does not establish a fresh read.
        cached = None
    expected_fresh = None if cached is None else prompt - cached
    fresh = timing.get("prompt_n", expected_fresh)
    tolerance = 2 if profile == "gemma" else 0
    if expected_fresh is not None and (not integer(fresh, 1)
                                       or abs(fresh - expected_fresh) > tolerance):
        raise CheckError("engine prefill count disagrees with observed prompt/cache counts")
    require(cached is None or cached <= MAX_SHARED_TOKENS, "unexpected cache reuse")

    prompt_ms = timing.get("prompt_ms")
    prefill_tps = (fresh * 1000 / prompt_ms if cached is not None and positive_timing(prompt_ms)
                   else None)
    decode_tps, decode_source, decode_count = decode_measurement(timing, output, profile)
    return {
        "prompt_tokens": prompt, "output_tokens": output, "cached_tokens": cached,
        "fresh_tokens": fresh, "engine_decode_tokens": decode_count,
        "decode_rate_source": decode_source,
        "decode_count_differs_by_one": (decode_tps is not None and decode_count is not None
                                        and decode_count != output),
        "prefill_ms": rounded(prompt_ms) if prefill_tps is not None else None,
        "decode_ms": rounded(timing["predicted_ms"]) if decode_tps is not None else None,
        "prefill_tps": rounded(prefill_tps), "decode_tps": rounded(decode_tps),
        "comparable": cached is not None,
    }


def chat_record(chat, wall_ms, reasoning_key):
    return {
        "finish": chat.finish, "usage": chat.usage, "timings": chat.timings,
        "ttft_ms": rounded(chat.first_ms), "first_delta": chat.first_kind,
        "first_answer_ms": rounded(chat.answer_ms), "wall_ms": rounded(wall_ms),
        "dispatch_monotonic_s": round(chat.dispatch_s, 3) if chat.dispatch_s is not None else None,
        "content": chat.message["content"], "tool_calls": chat.message.get("tool_calls", []),
        "separate_reasoning": bool(chat.message.get(reasoning_key, "").strip()),
    }


def rounded(number):
    return None if number is None else float(f"{number:.3g}")


def performance(endpoint, profile, emit):
    def measure(case, purpose, records, cap, seed):
        prompt = performance_prompt(case, records)
        record = {"phase": purpose, "case": case, "records": records, "max_tokens": cap,
                  "seed": seed, "prompt_sha256": hashlib.sha256(prompt.encode()).hexdigest()}
        try:
            chat, wall = endpoint.chat(payload(text_message(prompt), profile, True, cap, seed=seed))
        except CheckError as error:
            emit({**record, "failure": str(error)})
            raise
        record.update(chat_record(chat, wall, endpoint.reasoning_key))
        return chat, record

    chat, record = measure("warmup", "warmup", 16, 32, 1)
    emit(record)
    observed_usage(chat, 32)
    require(chat.first_kind == "answer", "warm-up did not produce visible output")
    for context in CONTEXTS:
        target = context - OUTPUT - CONTEXT_SLACK
        # Use usage from actual templated chats. A 1-token probe avoids assuming
        # a tokenizer endpoint or charging the full output budget during sizing.
        records = target // 24
        for index in range(1, 5):
            case = f"size-{context}-{index}"
            chat, record = measure(case, "sizing", records, 1, 1)
            emit(record)
            count, _ = observed_usage(chat, 1)
            if target - max(48, target // 100) <= count <= target - 12:
                break
            records = max(1, round(records * (target - 32) / count))
        else:
            raise CheckError(f"unable to size context {context} using observed usage")
        for repeat in range(1, REPEATS + 1):
            case = f"measure-{context}-{repeat}"
            chat, record = measure(case, "performance", records, OUTPUT, repeat)
            record.update(context=context, repeat=repeat)
            try:
                record.update(throughput(chat, OUTPUT, context, profile))
            except CheckError as error:
                emit({**record, "failure": str(error)})
                raise
            record["case_code_seen"] = chat.message["content"].lstrip().startswith(case)
            emit(record)


def summaries(rows):
    groups = []
    for context in CONTEXTS:
        requested = [row for row in rows if row["context"] == context]
        comparable = [row for row in requested if row["comparable"]]
        group = {"context": context, "valid_for_cache_comparison": len(comparable),
                 "recorded": len(requested), "planned": REPEATS,
                 "length_stops": sum(row["finish"] == "length" for row in requested),
                 "case_codes_seen": sum(row["case_code_seen"] for row in requested)}
        comparison_metrics = ("ttft_ms", "prefill_ms", "decode_ms", "prefill_tps", "decode_tps")
        for key in ("prompt_tokens", "output_tokens", "wall_ms", *comparison_metrics):
            seen = comparable if key in comparison_metrics else requested
            values = [row[key] for row in seen if row[key] is not None]
            group[key] = ({"n": len(values), "median": rounded(statistics.median(values)),
                           "min": min(values), "max": max(values)} if values else {"n": 0})
        groups.append(group)
    return groups


TOOL = {
    "type": "function",
    "function": {
        "name": "lookup_fixture",
        "description": "Look up a prerecorded, synthetic Bandit status record. No external actions.",
        "parameters": {
            "type": "object",
            "properties": {"record": {"type": "string", "enum": ["service", "upgrade"]},
                           "revision": {"type": "integer"}},
            "required": ["record", "revision"],
            "additionalProperties": False,
        },
    },
}

# Deliberately keep observations out of the initial instructions. A correct
# answer must preserve the tool IDs and consume both fixture results.
FIXTURE = {
    "service": {"state": "active", "generation": "42", "proof": "CEDAR-17"},
    "upgrade": {"state": "running", "decision": "hold", "proof": "BIRCH-94"},
}
TOOL_PROMPT = (
    "First call lookup_fixture for record 'service', revision 7. After receiving that "
    "result, call lookup_fixture for record 'upgrade', revision 7. Call one tool at a "
    "time in that order. After both results, output exactly one JSON object with string "
    "keys service_proof and upgrade_proof copied from the respective proof fields, "
    "and decision copied from the upgrade record. No Markdown."
)


def fixture_result(chat, record):
    calls = chat.message.get("tool_calls", [])
    require(chat.finish == "tool_calls" and len(calls) == 1, "expected exactly one tool call")
    call = calls[0]
    require(call["function"]["name"] == "lookup_fixture", "wrong tool name")
    args = strict_json(call["function"]["arguments"])
    require(isinstance(args, dict) and set(args) == {"record", "revision"}
            and args["record"] == record and type(args["revision"]) is int
            and args["revision"] == 7, "tool args do not match exact fixture schema and values")
    return {"role": "tool", "tool_call_id": call["id"],
            "content": json.dumps(FIXTURE[record], sort_keys=True)}


def check_final(chat, expected):
    require(chat.finish == "stop" and not chat.tools, "expected a completed final answer")
    require(strict_json(chat.message["content"]) == expected, "wrong final JSON answer")


def contract(endpoint, profile, emit):
    failures = []
    for stream in (False, True):
        mode = "stream" if stream else "nonstream"

        def send(case, turn, messages, *, thinking=False, tools=False):
            request = payload(messages, profile, stream, 512, thinking=thinking)
            if tools:
                request.update(tools=[TOOL], tool_choice="auto")
            record = {"phase": "contract", "case": case, "mode": mode, "turn": turn}
            try:
                chat, wall = endpoint.chat(request)
            except CheckError as error:
                emit({**record, "failure": str(error)})
                raise
            emit({**record, **chat_record(chat, wall, endpoint.reasoning_key)})
            return chat

        question = ("Calculate the sum of all integers from 1 through 9, then subtract 3. "
                    'Reason privately and return only one JSON object with the key "answer" '
                    "and your computed result as a string.")
        reasoning = send("reasoning", 1, text_message(question), thinking=True)
        try:
            require(reasoning.message.get(endpoint.reasoning_key, "").strip(),
                    "no separate nonempty reasoning text")
            require("<think>" not in reasoning.message["content"]
                    and "</think>" not in reasoning.message["content"],
                    "reasoning markers leaked into visible content")
            check_final(reasoning, {"answer": "42"})
            emit({"phase": "verdict", "mode": mode, "case": "reasoning", "passed": True})
        except CheckError as error:
            failures.append((mode, "reasoning", str(error)))
            emit({"phase": "verdict", "mode": mode, "case": "reasoning",
                  "passed": False, "failure": str(error)})

        messages = text_message(TOOL_PROMPT)
        error_message = None
        for turn, name in enumerate(FIXTURE, 1):
            chat = send("tools", turn, messages, tools=True)
            try:
                tool_message = fixture_result(chat, name)
                require(tool_message["tool_call_id"] not in {
                    message["tool_call_id"] for message in messages if message["role"] == "tool"
                }, "tool id reused across turns")
            except CheckError as error:
                error_message = str(error)
                break
            messages.extend((chat.message, tool_message))
            emit({"phase": "mock_tool", "mode": mode, "turn": turn, **tool_message})
        if error_message is None:
            chat = send("tools", 3, messages, tools=True)
            try:
                check_final(chat, {"service_proof": FIXTURE["service"]["proof"],
                                   "upgrade_proof": FIXTURE["upgrade"]["proof"],
                                   "decision": FIXTURE["upgrade"]["decision"]})
            except CheckError as error:
                error_message = str(error)
        emit({"phase": "verdict", "mode": mode, "case": "tools",
              "passed": error_message is None, "failure": error_message})
        if error_message is not None:
            failures.append((mode, "tools", error_message))
    return failures


QUALITY_TASKS = {
    "list-merge": (
        "Two imported NixOS modules define the same service's list at default priority: "
        '["one"] and ["two"]. The option is described only as a list of strings. Explain '
        "what NixOS does with both values and how to guarantee only two or put two first. "
        "Use small Nix examples without inventing a service option."
    ),
    "systemd": (
        "A running NixOS host's systemd inference unit failed after a generation change. "
        "You have SSH read access and no permission to restart or deploy. Give a focused "
        "diagnostic sequence, including how to identify what was booted versus activated "
        "and how to narrow logs. The unit name is llama-server.service."
    ),
    "secrets": (
        "A NixOS service needs a token managed by sops-nix. Explain how to reference the "
        "runtime secret in configuration without exposing it through the Nix store, then "
        "give a read-only way to detect path/ownership trouble without printing the value. "
        "Assume the service accepts a token file; do not write or deploy changes."
    ),
}


def quality(endpoint, profile, emit):
    for name, question in QUALITY_TASKS.items():
        chat, wall = endpoint.chat(payload(text_message(question), profile, False, 768))
        emit({"phase": "quality", "case": name, "max_tokens": 768, "prompt": question,
              **chat_record(chat, wall, endpoint.reasoning_key)})
