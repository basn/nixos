"""Strict, single-choice OpenAI chat reader shared by the benchmark and probes."""

import http.client
import ipaddress
import json
import math
import socket
import subprocess
import time
from contextlib import contextmanager
from urllib.parse import urlsplit


BANDIT_LAN = ipaddress.ip_address("192.168.180.10")


class CheckError(Exception):
    """Unusable response, failed probe or unsafe benchmark condition."""


def require(condition, message):
    if not condition:
        raise CheckError(message)


def strict_json(value):
    def object_pairs(pairs):
        result = dict(pairs)
        require(len(result) == len(pairs), "duplicate JSON key")
        return result

    def invalid_constant(_):
        raise CheckError("nonfinite JSON constant")

    def finite_float(value):
        number = float(value)
        require(math.isfinite(number), "nonfinite JSON number")
        return number

    try:
        return json.loads(value, object_pairs_hook=object_pairs, parse_constant=invalid_constant,
                          parse_float=finite_float)
    except (ValueError, UnicodeError) as error:
        raise CheckError("invalid JSON") from error


def integer(value, minimum=0):
    return type(value) is int and value >= minimum


def sse_events(source, check):
    """Yield SSE data events; the caller must require the terminal [DONE]."""
    data = []
    remaining = 8 * 1024 * 1024
    while True:
        check()
        line = source.readline(min(remaining + 1, 1024 * 1024 + 1))
        if not line:
            require(not data, "unterminated SSE frame")
            return
        remaining -= len(line)
        require(remaining >= 0 and line.endswith(b"\n"), "oversize or incomplete SSE line")
        line = line.rstrip(b"\r\n")
        if not line:
            if data:
                yield b"\n".join(data)
                data.clear()
        elif line == b"data":
            data.append(b"")
        elif line.startswith(b"data:"):
            data.append(line[5:].removeprefix(b" "))


class Chat:
    def __init__(self, reasoning_key):
        self.reasoning_key = reasoning_key
        self.message = {"role": "assistant", "content": ""}
        self.tools = {}
        self.finish = None
        self.first_ms = None
        self.first_kind = None
        self.answer_ms = None
        self.usage = None
        self.timings = None
        self.dispatch_s = None

    def apply(self, delta, elapsed, streaming):
        require(isinstance(delta, dict), "invalid assistant message/delta")
        require(delta.get("role", "assistant") == "assistant", "unexpected assistant role")
        for field in {"reasoning", "reasoning_content"} - {self.reasoning_key}:
            require(delta.get(field) in ("", None), "unexpected reasoning field")
        kinds = []
        for key, kind in ((self.reasoning_key, "reasoning"), ("content", "answer")):
            value = delta.get(key)
            require(value is None or isinstance(value, str), f"non-text {key}")
            if value:
                self.message[key] = self.message.get(key, "") + value
                kinds.append(kind)
        calls = delta.get("tool_calls", [])
        require(isinstance(calls, list), "invalid tool_calls")
        for position, call in enumerate(calls):
            require(isinstance(call, dict), "invalid tool call")
            index = call.get("index") if streaming else position
            require(integer(index) and index < 64, "invalid tool call index")
            result = self.tools.setdefault(index, {"id": "", "type": "function",
                                                    "function": {"name": "", "arguments": ""}})
            require(call.get("type", "function") == "function", "unsupported tool call type")
            identifier = call.get("id", "")
            require(isinstance(identifier, str), "non-text tool id")
            result["id"] += identifier
            function = call.get("function", {})
            require(isinstance(function, dict), "invalid tool function")
            for key in ("name", "arguments"):
                fragment = function.get(key, "")
                require(isinstance(fragment, str), f"non-text tool {key}")
                result["function"][key] += fragment
                if fragment:
                    kinds.append("tool_call")
        if streaming and kinds:
            if self.first_ms is None:
                self.first_ms, self.first_kind = elapsed, kinds[0]
            if self.answer_ms is None and any(kind != "reasoning" for kind in kinds):
                self.answer_ms = elapsed

    def add(self, frame, model, elapsed=None):
        streaming = elapsed is not None
        require(isinstance(frame, dict) and "error" not in frame, "API returned an error frame")
        require(frame.get("model") == model, "response model differs from advertised model")
        require(not frame.get("truncated"), "server reports input truncation")
        choices = frame.get("choices")
        require(isinstance(choices, list) and len(choices) <= 1, "expected one choice")
        for key in ("usage", "timings"):
            if frame.get(key) is not None:
                require(isinstance(frame[key], dict), f"invalid {key}")
                setattr(self, key, frame[key])
        if not choices:
            require(streaming and self.finish and frame.get("usage") is not None,
                    "unexpected empty choices")
            return
        require(self.finish is None, "choice after finish")
        choice = choices[0]
        require(isinstance(choice, dict) and type(choice.get("index")) is int
                and choice["index"] == 0, "unexpected choice index")
        self.apply(choice.get("delta" if streaming else "message"), elapsed, streaming)
        self.finish = choice.get("finish_reason")
        require(self.finish is None or self.finish in ("stop", "length", "tool_calls"),
                "unexpected finish reason")

    def complete(self):
        require(self.finish is not None, "missing finish reason")
        if self.tools:
            require(sorted(self.tools) == list(range(len(self.tools))), "noncontiguous tool indexes")
            calls = [self.tools[index] for index in sorted(self.tools)]
            ids = [call["id"] for call in calls]
            require(all(ids) and len(ids) == len(set(ids)), "missing or duplicate tool id")
            require(all(call["function"]["name"] for call in calls), "missing tool name")
            self.message["tool_calls"] = calls
        require(bool(self.tools) == (self.finish == "tool_calls"), "tool calls disagree with finish reason")
        return self


def read_chat(source, model, reasoning_key, streaming, started, check):
    chat = Chat(reasoning_key)
    if streaming:
        for data in sse_events(source, check):
            if data == b"[DONE]":
                return chat.complete()
            chat.add(strict_json(data), model, 1000 * (time.monotonic() - started))
        raise CheckError("stream ended without [DONE]")
    chat.add(read_json(source), model)
    return chat.complete()


def read_json(source):
    limit = 8 * 1024 * 1024
    data = source.read(limit + 1)
    require(len(data) <= limit, "oversize HTTP reply")
    return strict_json(data)


class Endpoint:
    def __init__(self, base, model, key, reasoning_key, guard, timeout):
        parsed = urlsplit(base)
        try:
            address = ipaddress.ip_address(parsed.hostname)
            self.port = parsed.port
        except ValueError as error:
            raise CheckError("URL must use a numeric local address and explicit port") from error
        local = address.is_loopback or address == BANDIT_LAN
        require(parsed.scheme == "http" and local and self.port and parsed.path.rstrip("/") == "/v1"
                and not (parsed.username or parsed.password or parsed.query or parsed.fragment),
                "URL must be HTTP on loopback or Bandit's LAN IP, with /v1 and no credentials")
        self.host = parsed.hostname
        self.address = address
        self.model = model
        self.key = key
        self.reasoning_key = reasoning_key
        self.guard = guard
        self.timeout = timeout

    def check_local(self):
        if self.address.is_loopback:
            return
        try:
            response = subprocess.run(["ip", "-j", "-4", "address", "show", "to", f"{BANDIT_LAN}/32"],
                                      capture_output=True, check=True, timeout=3)
            addresses = strict_json(response.stdout)
            assigned = {address.get("local") for interface in addresses
                        if interface.get("ifname") not in (None, "wt0")
                        for address in interface.get("addr_info", [])}
        except (OSError, subprocess.SubprocessError, AttributeError, TypeError) as error:
            raise CheckError("cannot verify Bandit's local LAN address") from error
        require(str(self.address) in assigned, "target LAN address is not local to a non-wt0 interface")

    @contextmanager
    def request(self, path, payload=None):
        self.guard.check()
        headers = {"Accept": "text/event-stream" if payload and payload.get("stream")
                   else "application/json"}
        if self.key:
            headers["Authorization"] = "Bearer " + self.key
        body = None
        if payload is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(payload, allow_nan=False).encode()
        conn = http.client.HTTPConnection(self.host, self.port, timeout=self.timeout)
        started = time.monotonic()
        try:
            conn.connect()
            with self.guard.watch(conn.sock, started + self.timeout):
                conn.request("GET" if body is None else "POST", "/v1/" + path, body, headers)
                with conn.getresponse() as response:
                    require(response.status == 200, f"HTTP {response.status} for /v1/{path}")
                    require(response.headers.get_content_type() == headers["Accept"],
                            f"unexpected media type for /v1/{path}")
                    yield response, started
                self.guard.check()
        except (OSError, http.client.HTTPException) as error:
            self.guard.check()
            raise CheckError(f"transport error for /v1/{path}: {type(error).__name__}") from error
        finally:
            conn.close()

    def models(self):
        with self.request("models") as (response, _):
            body = read_json(response)
            require(isinstance(body, dict) and isinstance(body.get("data"), list)
                    and all(isinstance(item, dict) and isinstance(item.get("id"), str)
                            for item in body["data"]), "invalid /v1/models payload")
            ids = [item["id"] for item in body["data"]]
            require(ids.count(self.model) == 1, "expected model id missing or duplicated in /v1/models")
            return ids, body["data"][ids.index(self.model)]

    def chat(self, payload):
        with self.request("chat/completions", {"model": self.model, **payload}) as (response, started):
            chat = read_chat(response, self.model, self.reasoning_key, payload["stream"],
                             started, self.guard.check)
            chat.dispatch_s = started
            wall_ms = 1000 * (time.monotonic() - started)
        return chat, wall_ms


def shutdown(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
