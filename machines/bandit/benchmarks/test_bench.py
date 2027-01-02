"""Synthetic, offline checks: no HTTP sockets, GPU queries or model loading."""

import io
import json
import tempfile
import time
import unittest
from contextlib import nullcontext
from pathlib import Path
from unittest.mock import Mock, patch

from openai_wire import Chat, CheckError, Endpoint, read_chat, strict_json
from resources import QUIET_SAMPLES, Monitor, balanced_gate, enforce
from workloads import (CONTEXTS, CONTEXT_SLACK, FIXTURE, OUTPUT, REPEATS, TOOL, contract,
                       fixture_result, performance, summaries, throughput)


MODEL = "fixture"
REASONING = "reasoning_content"


def frame(delta=None, finish=None, *, stream=True, **extra):
    choice = {"index": 0, "finish_reason": finish,
              "delta" if stream else "message": delta}
    return {"model": MODEL, "choices": [choice], **extra}


def read(frames, stream=True, done=True):
    if stream:
        body = b": keepalive\r\n\r\n"
        for item in frames:
            body += b"data: " + json.dumps(item).encode() + b"\r\n\r\n"
        if done:
            body += b"data: [DONE]\r\n\r\n"
    else:
        body = json.dumps(frames[0]).encode()
    return read_chat(io.BytesIO(body), MODEL, REASONING, stream, time.monotonic(), lambda: None)


def tool_call(name, identifier, arguments, index=None):
    call = {"id": identifier, "type": "function",
            "function": {"name": name, "arguments": arguments}}
    if index is not None:
        call["index"] = index
    return call


def text_reply(content, *, reasoning=None, stream=False, finish="stop"):
    delta = {"role": "assistant", "content": content}
    if reasoning is not None:
        delta[REASONING] = reasoning
    if stream:
        return read([frame({"role": "assistant"}), frame(delta), frame({}, finish)])
    return read([frame(delta, finish, stream=False)], stream=False)


class WireTests(unittest.TestCase):
    def test_strata_models_keeps_context_of_selected_model(self):
        endpoint = Endpoint("http://127.0.0.1:8080/v1", MODEL, None, REASONING, None, 10)
        entries = [{"id": "other", "context_length": 32768},
                   {"id": MODEL, "context_length": 65536}]
        response = io.BytesIO(json.dumps({"data": entries}).encode())
        with patch.object(endpoint, "request", return_value=nullcontext((response, 0))) as request:
            ids, selected = endpoint.models()
        request.assert_called_once_with("models")
        self.assertEqual(ids, ["other", MODEL])
        self.assertEqual(selected["context_length"], 65536)

    def test_fragmented_stream_with_reasoning_and_tool_call(self):
        begin = tool_call("lookup_", "call1", '{"record":', index=0)
        continuation = {"index": 0, "function": {"name": "fixture",
                                                 "arguments": '"service","revision":7}'}}
        chat = read([
            frame({"role": "assistant", "content": ""}),
            frame({REASONING: "separate"}),
            frame({"tool_calls": [begin]}),
            frame({"tool_calls": [continuation]}),
            frame({}, "tool_calls", timings={"prompt_ms": 3}),
            {"model": MODEL, "choices": [], "usage": {"prompt_tokens": 1}},
        ])
        self.assertEqual(chat.first_kind, "reasoning")
        self.assertGreaterEqual(chat.answer_ms, chat.first_ms)
        self.assertEqual(chat.timings, {"prompt_ms": 3})
        self.assertEqual(chat.usage, {"prompt_tokens": 1})
        result = fixture_result(chat, "service")
        self.assertEqual(result["tool_call_id"], "call1")
        self.assertEqual(json.loads(result["content"]), FIXTURE["service"])

    def test_nonstream_timing_and_invalid_json(self):
        self.assertIsNone(text_reply("42").first_ms)
        for value in ('{"x":1,"x":2}', "NaN", "1e999", "```json\n{}\n```"):
            with self.subTest(value=value), self.assertRaises(CheckError):
                strict_json(value)

    def test_bad_streams(self):
        for frames, done in (
            ([frame({"content": "first"}), frame({}, "stop")], False),
            ([frame({"content": "first"}), {"error": {}}], True),
            ([frame({"content": "first"})], True),
            ([frame({}, "stop"), frame({"content": "late"})], True),
            ([frame({}, "stop", truncated=True)], True),
            ([{**frame({}, "stop"), "model": "wrong"}], True),
            ([frame({"reasoning": "wrong field"}, "stop")], True),
        ):
            with self.subTest(frames=frames, done=done), self.assertRaises(CheckError):
                read(frames, done=done)

    def test_strict_tool_args_and_ids(self):
        for arguments in (
            '{"record":"service","revision":"7"}',
            '{"record":"service","revision":7.0}',
            '{"record":"service","revision":7,"extra":false}',
            '{"record":"service","revision":7,"revision":7}',
        ):
            with self.subTest(arguments=arguments), self.assertRaises(CheckError):
                call = tool_call("lookup_fixture", "id", arguments)
                chat = read([frame({"tool_calls": [call]}, "tool_calls", stream=False)], stream=False)
                fixture_result(chat, "service")
        duplicate = [tool_call("lookup_fixture", "same", "{}")] * 2
        with self.assertRaisesRegex(CheckError, "duplicate tool id"):
            read([frame({"tool_calls": duplicate}, "tool_calls", stream=False)], stream=False)

    def test_reject_remote_url_and_credentials(self):
        for url in ("http://example.test:8080/v1", "http://127.0.0.1:8080/v1?x=y",
                    "http://user:pass@127.0.0.1:8080/v1", "http://localhost:8080/v1",
                    "https://127.0.0.1:8080/v1", "http://100.86.31.113:8080/v1",
                    "http://192.168.180.11:8080/v1", "http://192.168.195.20:8080/v1"):
            with self.subTest(url=url), self.assertRaises(CheckError):
                Endpoint(url, MODEL, None, REASONING, None, 10)
        self.assertEqual(Endpoint("http://[::1]:8080/v1", MODEL, None, REASONING, None, 10).host,
                         "::1")
    def test_bandit_lan_address_must_be_assigned_locally(self):
        endpoint = Endpoint("http://192.168.180.10:8080/v1", MODEL, None, REASONING, None, 10)
        with patch("openai_wire.subprocess.run") as command:
            command.return_value.stdout = b'[{"ifname":"enp6s0","addr_info":[{"local":"192.168.180.10"}]}]'
            endpoint.check_local()
            command.assert_called_once_with(["ip", "-j", "-4", "address", "show", "to", "192.168.180.10/32"],
                                            capture_output=True, check=True, timeout=3)
            for addresses in (b'[]', b'[{"ifname":"wt0","addr_info":[{"local":"192.168.180.10"}]}]',
                              b'[{"ifname":"enp6s0","addr_info":[{"local":"192.168.180.11"}]}]'):
                command.return_value.stdout = addresses
                with self.subTest(addresses=addresses), self.assertRaisesRegex(CheckError, "not local"):
                    endpoint.check_local()


class ModelStub:
    reasoning_key = REASONING

    def __init__(self, wrong_final=False):
        self.wrong_final = wrong_final

    def chat(self, request):
        messages, stream = request["messages"], request["stream"]
        if "tools" not in request:
            return text_reply('{"answer":"42"}', reasoning="computed privately", stream=stream), 10
        if request["tools"] != [TOOL] or request.get("strata_mcp") is not False:
            raise AssertionError("unexpected tool settings")
        step = len(messages) // 2
        if step == 2:
            expected = {"service_proof": FIXTURE["service"]["proof"],
                        "upgrade_proof": FIXTURE["upgrade"]["proof"], "decision": "hold"}
            self.check_replay(messages, 3, "upgrade")
            return text_reply(json.dumps({} if self.wrong_final else expected), stream=stream), 10
        if step == 1:
            self.check_replay(messages, 1, "service")
        record = ("service", "upgrade")[step]
        call = tool_call("lookup_fixture", f"call{step}", json.dumps({"record": record, "revision": 7}),
                         index=0 if stream else None)
        delta = {"tool_calls": [call]}
        frames = [frame(delta), frame({}, "tool_calls")] if stream else [
            frame(delta, "tool_calls", stream=False)]
        return read(frames, stream=stream), 10

    @staticmethod
    def check_replay(messages, index, record):
        assistant, tool = messages[index:index + 2]
        if (assistant["role"], tool["role"]) != ("assistant", "tool"):
            raise AssertionError("unexpected replay roles")
        if assistant["tool_calls"][0]["id"] != tool["tool_call_id"]:
            raise AssertionError("tool ID replay was lost")
        if json.loads(tool["content"]) != FIXTURE[record]:
            raise AssertionError("unexpected fixture result")


class ContractTests(unittest.TestCase):
    def test_both_modes_complete_two_tool_turns_and_reasoning(self):
        rows = []
        self.assertEqual(contract(ModelStub(), "compact-mtp", rows.append), [])
        self.assertEqual(sum(row["phase"] == "mock_tool" for row in rows), 4)
        self.assertEqual(sum(row.get("passed") is True for row in rows), 4)
        self.assertFalse(any(REASONING in row for row in rows))

    def test_wrong_final_is_not_a_pass(self):
        failures = contract(ModelStub(wrong_final=True), "compact-dflash2", lambda _: None)
        self.assertEqual([(mode, case) for mode, case, _ in failures],
                         [("nonstream", "tools"), ("stream", "tools")])


def perf_chat(prompt, output, cached, finish="length"):
    chat = Chat(REASONING)
    chat.first_kind = "answer"
    chat.first_ms = 56
    chat.finish = finish
    chat.message["content"] = "mock answer"
    chat.usage = {"prompt_tokens": prompt, "completion_tokens": output,
                  "total_tokens": prompt + output}
    chat.timings = {"prompt_ms": 2000, "predicted_ms": 1000,
                    "prompt_n": prompt - (cached or 0), "predicted_n": output}
    if cached is not None:
        chat.usage["prompt_tokens_details"] = {"cached_tokens": cached}
        chat.timings["cache_n"] = cached
    return chat


class PerformanceTests(unittest.TestCase):
    def test_sizing_and_each_context_reserve_output(self):
        class EndpointStub:
            reasoning_key = REASONING

            def chat(self, request):
                text = request["messages"][0]["content"]
                prompt = 19 + 17 * sum(line.startswith("Record ") for line in text.splitlines())
                return perf_chat(prompt, request["max_tokens"], 0), 3000

        rows = []
        performance(EndpointStub(), "gemma", rows.append)
        measured = [row for row in rows if row["phase"] == "performance"]
        self.assertEqual(len(measured), REPEATS * len(CONTEXTS))
        for context, group in zip(CONTEXTS, summaries(measured)):
            self.assertEqual(group["length_stops"], REPEATS)
            self.assertEqual(group["prefill_tps"]["n"], REPEATS)
            self.assertLessEqual(group["prompt_tokens"]["max"] + OUTPUT + CONTEXT_SLACK, context)

    def test_counts_cache_and_engine_disagreement(self):
        bound = 4096 - OUTPUT - CONTEXT_SLACK
        for chat in (perf_chat(bound + 1, OUTPUT, 0), perf_chat(bound - 200, OUTPUT, 0),
                     perf_chat(bound, OUTPUT, 500), perf_chat(bound, 10, 0)):
            with self.subTest(chat=chat.usage), self.assertRaises(CheckError):
                throughput(chat, OUTPUT, 4096, "gemma")
        self.assertIsNone(throughput(perf_chat(bound, OUTPUT, None), OUTPUT, 4096, "gemma")["prefill_tps"])
        early_eos = perf_chat(bound, 50, 0, finish="stop")
        self.assertEqual(throughput(early_eos, OUTPUT, 4096, "gemma")["output_tokens"], 50)
        early_eos.timings.update(predicted_n=49, predicted_per_second=49)
        one_token = throughput(early_eos, OUTPUT, 4096, "gemma")
        self.assertEqual(one_token["decode_tps"], 49)
        self.assertTrue(one_token["decode_count_differs_by_one"])
        early_eos.timings["predicted_n"] = 48
        self.assertIsNone(throughput(early_eos, OUTPUT, 4096, "gemma")["decode_tps"])
        early_eos.timings["prompt_n"] = 20
        with self.assertRaises(CheckError):
            throughput(early_eos, OUTPUT, 4096, "gemma")

    def test_strata_sse_preserves_direct_native_rate_separately_from_api_count(self):
        bound = 4096 - OUTPUT - CONTEXT_SLACK
        timing = {
            "cache_n": 5, "prompt_n": bound - 5, "prompt_ms": 2000.0, "wrapup_ms": 7.0,
            "predicted_n": OUTPUT, "predicted_ms": 1000.0, "predicted_per_second": 247.0,
        }
        usage = {"prompt_tokens": bound, "completion_tokens": OUTPUT, "total_tokens": bound + OUTPUT,
                 "prompt_tokens_details": {"cached_tokens": 5}}
        chat = read([
            frame({"content": "answer"}), frame({}, "length", timings=timing),
            {"model": MODEL, "choices": [], "usage": usage},
        ])
        result = throughput(chat, OUTPUT, 4096, "compact-dflash2")
        self.assertEqual(result["cached_tokens"], 5)
        self.assertAlmostEqual(result["prefill_tps"], (bound - 5) / 2, delta=5)
        self.assertEqual(result["decode_tps"], 247)
        self.assertEqual(result["decode_rate_source"], "timings.predicted_per_second")
        self.assertEqual(result["output_tokens"], OUTPUT)
        self.assertIsNone(result["engine_decode_tokens"])

        chat.timings = {**timing, "predicted_per_second": None}
        self.assertIsNone(throughput(chat, OUTPUT, 4096, "compact-mtp")["decode_tps"])
        chat.timings = {**timing, "prompt_n": timing["prompt_n"] + 1}
        with self.assertRaisesRegex(CheckError, "prefill count"):
            throughput(chat, OUTPUT, 4096, "compact-mtp")
        chat.timings = {**timing, "cache_n": 4}
        with self.assertRaisesRegex(CheckError, "cache accounting"):
            throughput(chat, OUTPUT, 4096, "compact-mtp")

    def test_strata_default_zero_without_timings_does_not_prove_cache_miss(self):
        bound = 4096 - OUTPUT - CONTEXT_SLACK
        chat = perf_chat(bound, OUTPUT, 0)
        chat.timings = None
        result = throughput(chat, OUTPUT, 4096, "compact-mtp")
        self.assertIsNone(result["cached_tokens"])
        self.assertFalse(result["comparable"])


def resource_row(timestamp=100):
    return {"gpu": "GPU-beef", "monotonic_s": timestamp, "vram_free_mib": 16000,
            "ram_available_mib": 30000, "gpu_temp_c": 66, "gpu_util_percent": 1,
            "oom_kills": 0, "swap_in_bytes": 100, "swap_out_bytes": 200, "swap_used_mib": 4,
            "memory_psi_avg10": {"some": 0, "full": 0}, "io_psi_avg10": {"some": 0, "full": 0}}


class ResourceTests(unittest.TestCase):
    def test_monitor_disconnects_active_client_and_refuses_new_work(self):
        initial = resource_row()
        monitor = Monitor(initial["gpu"], io.StringIO(), initial)
        sock = Mock()
        with self.assertRaisesRegex(CheckError, "VRAM"):
            with monitor.watch(sock, time.monotonic() + 10):
                with patch("resources.sample", return_value={**initial, "vram_free_mib": 0}):
                    monitor.poll()
        sock.shutdown.assert_called_once()
        with self.assertRaisesRegex(CheckError, "VRAM"):
            with monitor.watch(Mock(), time.monotonic() + 10):
                self.fail("guard admitted another request")

    def test_unsafe_resource_transitions(self):
        initial = resource_row()
        enforce(initial, initial, quiet=True)
        for change in (
            {"vram_free_mib": 500}, {"ram_available_mib": 2000}, {"gpu_temp_c": 83},
            {"memory_psi_avg10": {"some": 1, "full": 0.6}}, {"oom_kills": 1},
            {"swap_out_bytes": 100 * 1024 * 1024}, {"swap_in_bytes": 1},
            {"gpu_util_percent": 50}, {"io_psi_avg10": {"some": 10, "full": 6}},
        ):
            with self.subTest(change=change), self.assertRaises(CheckError):
                enforce({**initial, **change}, initial, quiet=True)

    def test_balanced_requires_recent_boot_bound_headroom_and_separate_budgets(self):
        evidence = {"schema": 1, "boot_id": "boot", "gpu": "GPU-beef",
                    "budget_mib": {"ram": 16000, "vram": 14500},
                    "samples": [resource_row(100 + index) for index in range(QUIET_SAMPLES)]}
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            path = Path(directory, "headroom.json")
            path.write_text(json.dumps(evidence))
            self.assertEqual(balanced_gate(path, "GPU-beef", now=111, boot="boot"), evidence)
            for now, gpu, boot in ((2000, "GPU-beef", "boot"), (111, "GPU-bad", "boot"),
                                   (111, "GPU-beef", "old-boot")):
                with self.subTest(now=now, gpu=gpu, boot=boot), self.assertRaises(CheckError):
                    balanced_gate(path, gpu, now=now, boot=boot)
            evidence["budget_mib"]["vram"] = 15500
            path.write_text(json.dumps(evidence))
            with self.assertRaisesRegex(CheckError, "reserved headroom"):
                balanced_gate(path, "GPU-beef", now=111, boot="boot")


if __name__ == "__main__":
    unittest.main()
