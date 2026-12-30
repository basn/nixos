#!/usr/bin/env python3
"""Exercise the pinned Strata Qwen4 HTTP service with Hermes' installed SDK."""

import argparse
from contextlib import contextmanager, redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import tomllib
from types import SimpleNamespace
import unittest
from unittest.mock import patch


MODEL = "qwen4-35b-a3b-compact"
MESSAGES = [{"role": "user", "content": "Look up postal code 75001 for three days."}]
TOOLS = [{
    "type": "function",
    "function": {
        "name": "get_weather",
        "parameters": {
            "type": "object",
            "properties": {"postal_code": {"type": "string"}, "days": {"type": "integer"}},
            "required": ["postal_code", "days"],
        },
    },
}]
THOUGHT = "Check the weather first."
TOOL_TOKENS = THOUGHT + """</think>

<tool_call>
<function=get_weather>
<parameter=postal_code>
75001
</parameter>
<parameter=days>
3
</parameter>
</function>
</tool_call>"""
ANSWER = "The forecast says sunny."
TOOL_RESULT = "sunny for three days"


@contextmanager
def loopback_only():
    """Keep accidental remote metadata requests from leaving the test process."""
    getaddrinfo, connect = socket.getaddrinfo, socket.socket.connect

    def resolve(host, *args, **kwargs):
        if host not in ("127.0.0.1", b"127.0.0.1"):
            raise AssertionError(f"Unexpected DNS lookup: {host}")
        return getaddrinfo(host, *args, **kwargs)

    def dial(sock, address):
        if not isinstance(address, tuple) or address[0] != "127.0.0.1":
            raise AssertionError(f"Unexpected socket destination: {address}")
        return connect(sock, address)

    with patch.object(socket, "getaddrinfo", resolve), patch.object(socket.socket, "connect", dial):
        yield


class HermesChat(unittest.TestCase):
    @contextmanager
    def server(self, script, context=32768):
        import httpx
        from openai import OpenAI
        from serve.server import ByteTokenizer, ChatTemplate, MockEngine, Service, serve

        tokenizer = ByteTokenizer()
        engine = MockEngine(tokenizer, script, max_context=context)
        template = ChatTemplate(self.terminal / "tests/data/qwen4/chat_template.jinja")
        self.assertTrue(template._is_qwen4)
        service = Service(engine, tokenizer, template, model_name=MODEL)
        service.model_arch = "qwen4exp_q4_lite"
        service.set_family("qwen4")
        httpd = serve(service, port=0)
        try:
            base_url = f"http://127.0.0.1:{httpd.server_port}/v1"
            with OpenAI(base_url=base_url, api_key="offline-test", max_retries=0,
                        http_client=httpx.Client(trust_env=False, timeout=5)) as client:
                yield client, engine
        finally:
            httpd.shutdown()
            httpd.server_close()
            service.set_family(None)

    def test_chat_tool_round_trip(self):
        from openai.types.chat import ChatCompletion
        from agent.chat_completion_helpers_relay import RelayChatAccumulator
        from agent.transports.chat_completions import ChatCompletionsTransport
        from providers import get_provider_profile

        profile = get_provider_profile("custom")
        self.assertIsNotNone(profile)

        for streaming in (False, True):
            with self.subTest(streaming=streaming), self.server(
                [TOOL_TOKENS, "Read the result.</think>\n\n" + ANSWER, ANSWER]
            ) as (client, engine):
                transport = ChatCompletionsTransport()

                def complete(messages, *, enabled=True, effort="medium"):
                    kwargs = transport.build_kwargs(
                        MODEL, messages, TOOLS, provider_profile=profile, base_url=str(client.base_url),
                        reasoning_config={"enabled": enabled, "effort": effort},
                    )
                    self.assertEqual(kwargs["reasoning_effort"], effort if enabled else "none")
                    if not streaming:
                        return client.chat.completions.create(**kwargs)
                    accumulator = RelayChatAccumulator()
                    envelope = {}
                    finishes = []
                    with client.chat.completions.create(**kwargs, stream=True,
                                                        stream_options={"include_usage": True}) as chunks:
                        for chunk in chunks:
                            if not envelope:
                                envelope.update(id=chunk.id, created=chunk.created, object="chat.completion")
                            finishes.extend(choice.finish_reason for choice in chunk.choices if choice.finish_reason)
                            accumulator.observe(chunk.model_dump(exclude_unset=True))
                    completed = accumulator.finalize()
                    self.assertEqual(finishes, [completed["choices"][0]["finish_reason"]])
                    completed["choices"][0]["index"] = 0
                    return ChatCompletion.model_validate({**envelope, **completed})

                first = complete(MESSAGES)
                parsed = transport.normalize_response(first)
                self.assertEqual(parsed.provider_data["reasoning_content"], THOUGHT)
                self.assertEqual(parsed.finish_reason, "tool_calls")
                self.assertFalse(parsed.content)
                self.assertEqual(len(parsed.tool_calls), 1)
                wire_call = first.choices[0].message.tool_calls[0]
                self.assertTrue(wire_call.id)
                self.assertEqual(wire_call.function.name, "get_weather")
                self.assertEqual(json.loads(wire_call.function.arguments), {"postal_code": "75001", "days": 3})
                first_prompt = engine.tok.decode(engine.last_prompt)
                self.assertIn("Reasoning effort is set to high.", first_prompt)
                self.assertTrue(first_prompt.endswith("<|im_start|>assistant\n<think>"))
                self.assertIn("<function={function-name}>", first_prompt)

                messages = [
                    *MESSAGES,
                    {"role": "assistant", "content": None, "tool_calls": [wire_call.model_dump()],
                     "reasoning_content": parsed.provider_data["reasoning_content"]},
                    {"role": "tool", "tool_call_id": wire_call.id, "content": TOOL_RESULT},
                ]
                final = complete(messages)
                parsed = transport.normalize_response(final)
                self.assertEqual(parsed.content, ANSWER)
                self.assertEqual(parsed.finish_reason, "stop")
                self.assertFalse(parsed.tool_calls)
                self.assertEqual(parsed.provider_data["reasoning_content"], "Read the result.")
                self.assertGreater(final.usage.prompt_tokens, first.usage.prompt_tokens)
                self.assertEqual(final.usage.total_tokens, final.usage.prompt_tokens + final.usage.completion_tokens)
                replay = engine.tok.decode(engine.last_prompt)
                self.assertIn(f"<think>{THOUGHT}</think>", replay)
                self.assertIn("<function=get_weather>", replay)
                self.assertIn("<parameter=postal_code>\n75001\n</parameter>", replay)
                self.assertIn(f"<|im_start|>tool\n{TOOL_RESULT}\n<|im_end|>", replay)

                off = complete(MESSAGES, enabled=False)
                self.assertEqual(off.choices[0].message.content, ANSWER)
                self.assertIsNone(getattr(off.choices[0].message, "reasoning_content", None))
                self.assertTrue(engine.tok.decode(engine.last_prompt).endswith("<think></think>"))

    def test_context_guard(self):
        from openai import BadRequestError
        from agent.agent_init import _enforce_minimum_context
        from agent.model_metadata import MINIMUM_CONTEXT_LENGTH, get_model_context_length

        self.assertEqual(MINIMUM_CONTEXT_LENGTH, 64000)
        for context in (32768, 65536):
            with self.subTest(context=context), self.server(ANSWER, context) as (client, engine):
                models = list(client.models.list())
                self.assertEqual(len(models), 1)
                self.assertEqual(models[0].id, MODEL)
                self.assertEqual(models[0].model_extra["context_length"], context)
                base_url = str(client.base_url)

                def guard(explicit=None):
                    observed = get_model_context_length(
                        MODEL, base_url=base_url, api_key="offline-test", provider="custom",
                        custom_providers=[], config_context_length=explicit,
                    )
                    self.assertEqual(observed, context if explicit is None else explicit)
                    _enforce_minimum_context(SimpleNamespace(
                        model=MODEL, base_url=base_url, provider="custom", _ollama_num_ctx=None,
                        _config_context_length=explicit,
                        context_compressor=SimpleNamespace(context_length=observed),
                    ))

                if context == 32768:
                    with self.assertRaisesRegex(ValueError, "32,768.*minimum 64,000"):
                        guard()
                    with self.assertRaisesRegex(ValueError, "32,768.*minimum 64,000"):
                        guard(context)
                    guard(65536)  # A false override bypasses Hermes' check; Strata still rejects.
                else:
                    guard()
                    guard(context)

                # ByteTokenizer gives a deterministic prompt between the two engine limits.
                kwargs = {
                    "model": MODEL, "messages": [{"role": "user", "content": "x" * 33000}],
                    "reasoning_effort": "none", "max_tokens": 64,
                }
                if context == 32768:
                    with self.assertRaisesRegex(BadRequestError, "exceeds the context window.*32768"):
                        client.chat.completions.create(**kwargs)
                    self.assertFalse(engine.last_prompt)
                else:
                    reply = client.chat.completions.create(**kwargs)
                    self.assertGreater(reply.usage.prompt_tokens, 32768)
                    self.assertEqual(reply.choices[0].message.content, ANSWER)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("strata_source", type=Path)
    parser.add_argument("hermes_source", type=Path)
    args = parser.parse_args()
    strata = args.strata_source.resolve()
    hermes = args.hermes_source.resolve()
    HermesChat.terminal = strata / "terminal"
    sys.path[:0] = [str(HermesChat.terminal), str(hermes)]
    import openai

    versions = (
        tomllib.loads((strata / "app/desktop/src-tauri/Cargo.toml").read_text())["package"]["version"],
        tomllib.loads((hermes / "pyproject.toml").read_text())["project"]["version"],
        openai.__version__,
    )
    if versions != ("0.2.46", "1.0.6", "2.54.0"):
        parser.error(f"Expected Strata 0.2.46, Hermes 1.0.6 and OpenAI SDK 2.54.0; found {versions}")
    with tempfile.TemporaryDirectory(prefix="strata-hermes-") as home, loopback_only(), patch.dict(
        os.environ, {"HOME": home, "HERMES_HOME": home, "NO_PROXY": "127.0.0.1"},
    ):
        with redirect_stdout(StringIO()) as log:
            result = unittest.main(argv=[sys.argv[0]], verbosity=2, exit=False).result
        if not result.wasSuccessful():
            print(log.getvalue(), end="")
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main())
