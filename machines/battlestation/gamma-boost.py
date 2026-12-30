"""On-demand Wayland gamma client for battlestation's DP-1."""

import argparse
import array
import fcntl
import hashlib
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import syslog


OUTPUT = "DP-1"
DESCRIPTION = "Samsung Electric Company Odyssey G5 HNAX900314 (DP-1)"
MANAGER = "zwlr_gamma_control_manager_v1"
PRESETS = {"normal": 1.0, "dusk": 1.35, "night": 1.8, "extreme": 3.0}
WAYLAND_TIMEOUT = 2
REQUEST_TIMEOUT = 12


class GammaError(Exception):
    pass


def parse_gamma(text):
    value = float(text)
    if not 1.0 <= value <= PRESETS["extreme"]:
        raise ValueError("gamma must be between 1.0 and 3.0")
    return value


def ramp(size, gamma):
    exponent = 1 / gamma
    levels = (round(65535 * (index / (size - 1)) ** exponent) for index in range(size))
    return array.array("H", levels).tobytes() * 3


def wayland_string(text):
    data = text.encode() + b"\0"
    return struct.pack("=I", len(data)) + data + b"\0" * (-len(data) % 4)


def read_wayland_string(data, offset=0):
    length = struct.unpack_from("=I", data, offset)[0]
    start = offset + 4
    return data[start : start + length - 1].decode(), start + ((length + 3) & ~3)


class GammaControl:
    """The small subset of the native Wayland protocol used by this client.

    Opcodes are in request/event order in wayland.xml and
    wlr-gamma-control-unstable-v1.xml. No event used here carries a file descriptor.
    """

    def __init__(self, connection):
        self.connection = connection
        self.next_id = 2
        self.registry = self.new_id()
        self.globals = {}
        self.outputs = {}
        self.target_global = None
        self.control = None
        self.size = None

    def new_id(self):
        object_id = self.next_id
        self.next_id += 1
        return object_id

    def request(self, object_id, opcode, payload=b""):
        self.connection.sendall(self.message(object_id, opcode, payload))

    @staticmethod
    def message(object_id, opcode, payload=b""):
        return struct.pack("=II", object_id, ((8 + len(payload)) << 16) | opcode) + payload

    def read_exact(self, size):
        data = bytearray()
        while len(data) < size:
            piece = self.connection.recv(size - len(data))
            if not piece:
                raise GammaError("Wayland compositor disconnected")
            data.extend(piece)
        return data

    def dispatch(self):
        object_id, header = struct.unpack("=II", self.read_exact(8))
        opcode = header & 0xFFFF
        size = header >> 16
        if size < 8 or size % 4:
            raise GammaError("invalid message from the Wayland compositor")
        payload = self.read_exact(size - 8)

        if object_id == 1 and opcode == 0:  # wl_display.error
            message, _ = read_wayland_string(payload, 8)
            raise GammaError(f"Wayland protocol error: {message}")
        if object_id == self.registry:
            name = struct.unpack_from("=I", payload)[0]
            if opcode == 0:  # wl_registry.global
                interface, offset = read_wayland_string(payload, 4)
                version = struct.unpack_from("=I", payload, offset)[0]
                self.globals[name] = (interface, version)
            elif opcode == 1:  # wl_registry.global_remove
                self.globals.pop(name, None)
                if name == self.target_global:
                    raise GammaError(f"{OUTPUT} was disconnected")
        if object_id in self.outputs and opcode in (4, 5):  # wl_output.name, description
            self.outputs[object_id][opcode], _ = read_wayland_string(payload)
        if object_id == self.control:
            if opcode == 0:  # zwlr_gamma_control_v1.gamma_size
                self.size = struct.unpack("=I", payload)[0]
            elif opcode == 1:  # zwlr_gamma_control_v1.failed
                raise GammaError(
                    f"{OUTPUT} gamma control was denied or lost (unsupported or already in use)"
                )
        return object_id, opcode

    def sync(self):
        callback = self.new_id()
        self.request(1, 0, struct.pack("=I", callback))  # wl_display.sync
        while self.dispatch() != (callback, 0):  # wl_callback.done
            pass

    def bind(self, name, interface, version):
        object_id = self.new_id()
        payload = struct.pack("=I", name) + wayland_string(interface)
        self.request(self.registry, 0, payload + struct.pack("=II", version, object_id))
        return object_id

    def acquire(self):
        self.request(1, 1, struct.pack("=I", self.registry))  # wl_display.get_registry
        self.sync()
        manager_global = next(
            (name for name, (interface, _) in self.globals.items() if interface == MANAGER),
            None,
        )
        if manager_global is None:
            raise GammaError(f"Wayland compositor does not advertise {MANAGER}")

        output_globals = {
            self.bind(name, interface, 4): name
            for name, (interface, version) in self.globals.items()
            if interface == "wl_output" and version >= 4
        }
        self.outputs = {output_id: {} for output_id in output_globals}
        self.sync()
        targets = [
            output_id
            for output_id, properties in self.outputs.items()
            if properties.get(4) == OUTPUT
            and properties.get(5) == DESCRIPTION
            and output_globals[output_id] in self.globals
        ]
        if len(targets) != 1:
            raise GammaError(f"expected exactly one {OUTPUT} with the configured Odyssey G5 identity")

        target = targets[0]
        self.target_global = output_globals[target]
        manager = self.bind(manager_global, MANAGER, 1)
        self.control = self.new_id()
        self.request(manager, 0, struct.pack("=II", self.control, target))  # get_gamma_control
        self.sync()
        if self.size is None or not 2 <= self.size <= 65536:
            raise GammaError(f"{OUTPUT} did not provide a usable gamma ramp size")

    def apply(self, gamma):
        # set_gamma passes a descriptor via SCM_RIGHTS; it has no inline arguments.
        with os.fdopen(os.memfd_create("gamma-boost", os.MFD_CLOEXEC), "w+b") as table:
            table.write(ramp(self.size, gamma))
            table.flush()
            table.seek(0)
            request = self.message(self.control, 0)
            fds = array.array("i", [table.fileno()])
            sent = self.connection.sendmsg(
                [request], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, fds)]
            )
            self.connection.sendall(request[sent:])
        self.sync()

    def reset(self):
        self.request(self.control, 1)  # zwlr_gamma_control_v1.destroy restores the original ramp
        self.sync()


def remembered_gamma(state_path):
    try:
        value = parse_gamma(state_path.read_text())
    except (FileNotFoundError, ValueError):
        return PRESETS["dusk"]
    return value if value > PRESETS["normal"] else PRESETS["dusk"]


def remember_gamma(state_path, value):
    pending = state_path.with_suffix(".tmp")
    pending.write_text(f"{value}\n")
    pending.replace(state_path)


def run_worker(listener, wayland_path, state_path):
    # This process owns the Wayland connection only while a boost is active.
    with listener, socket.socket(socket.AF_UNIX) as wayland:
        gamma = GammaControl(wayland)
        active = False
        while True:
            watched = [listener, wayland] if active else [listener]
            ready, _, _ = select.select(watched, [], [], None if active else REQUEST_TIMEOUT)
            if not ready:
                return
            if listener not in ready:
                gamma.dispatch()
                continue
            client, _ = listener.accept()
            with client:
                client.settimeout(WAYLAND_TIMEOUT)
                command = client.recv(128).decode()
                if not command:
                    continue
                try:
                    if command == "toggle":
                        value = PRESETS["normal"] if active else remembered_gamma(state_path)
                    else:
                        value = parse_gamma(command)
                    if value == PRESETS["normal"]:
                        if active:
                            gamma.reset()
                        active = False
                    else:
                        if not active:
                            wayland.settimeout(WAYLAND_TIMEOUT)
                            try:
                                wayland.connect(str(wayland_path))
                            except OSError as error:
                                raise GammaError(
                                    f"cannot connect to Wayland socket {wayland_path}: {error.strerror}"
                                ) from error
                            gamma.acquire()
                        gamma.apply(value)
                        remember_gamma(state_path, value)
                        active = True
                    response = "ok"
                except (GammaError, OSError, ValueError) as error:
                    response = str(error)
                    active = False
                if not active:
                    # Release ownership and stop accepting commands before replying.
                    wayland.close()
                    listener.close()
                try:
                    client.sendall(response.encode())
                except BrokenPipeError:
                    pass
                if not active:
                    return


def send_command(runtime, wayland_path, command):
    session = hashlib.sha256(os.fsencode(wayland_path)).hexdigest()[:16]
    base = runtime / f"gamma-boost-{session}"
    address = str(base.with_suffix(".sock"))
    state_path = base.with_suffix(".last")
    # Keep one lock file for the session; unlinking it would split concurrent callers.
    with base.with_suffix(".lock").open("a") as lock, socket.socket(
        socket.AF_UNIX, socket.SOCK_SEQPACKET
    ) as client:
        fcntl.flock(lock, fcntl.LOCK_EX)
        client.settimeout(REQUEST_TIMEOUT)
        try:
            client.connect(address)
        except (FileNotFoundError, ConnectionRefusedError):
            if command == str(PRESETS["normal"]):
                return
            # Only a caller holding the lock can remove a stale socket or start a worker.
            with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as listener:
                Path(address).unlink(missing_ok=True)
                listener.bind(address)
                listener.listen(1)
                client.connect(address)
                subprocess.Popen(
                    [
                        sys.executable,
                        __file__,
                        "--worker",
                        str(listener.fileno()),
                        str(wayland_path),
                        str(state_path),
                    ],
                    pass_fds=(listener.fileno(),),
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
        client.sendall(command.encode())
        response = client.recv(4096).decode()
        if response != "ok":
            raise GammaError(response or "gamma client exited before acknowledging the request")


def main():
    if len(sys.argv) == 5 and sys.argv[1] == "--worker":
        try:
            run_worker(socket.socket(fileno=int(sys.argv[2])), Path(sys.argv[3]), Path(sys.argv[4]))
        except (GammaError, OSError) as error:
            syslog.openlog("gamma-boost")
            syslog.syslog(syslog.LOG_WARNING, str(error))
        return 0

    parser = argparse.ArgumentParser(
        prog="gamma-boost", description=f"Control gamma on {OUTPUT} in the Umbriel session."
    )
    commands = parser.add_subparsers(dest="command", required=True)
    for preset in PRESETS:
        commands.add_parser(preset, help=f"select gamma {PRESETS[preset]}")
    commands.add_parser("toggle", help="toggle the last successful boost")
    commands.add_parser("set", help="select gamma from 1.0 to 3.0").add_argument("gamma")
    args = parser.parse_args()
    try:
        value = parse_gamma(args.gamma) if args.command == "set" else PRESETS.get(args.command)
    except ValueError:
        parser.error("gamma must be a number between 1.0 and 3.0")
    try:
        runtime = Path(os.environ.get("XDG_RUNTIME_DIR", ""))
        if not runtime.is_absolute():
            raise GammaError("XDG_RUNTIME_DIR must be an absolute path")
        wayland_path = runtime / os.environ.get("WAYLAND_DISPLAY", "wayland-0")
        send_command(runtime, wayland_path, "toggle" if value is None else str(value))
    except (GammaError, OSError) as error:
        print(f"gamma-boost: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
