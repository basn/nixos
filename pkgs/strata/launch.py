#!/usr/bin/env python3
"""Prepare pinned Qwen4 Compact files or run the Strata 0.2.46 offline API."""

import argparse
import csv
import fcntl
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile


MANIFEST_FILE = Path(__file__).with_name("manifest.json")
MODEL = "Qwen4-35B-A3B-Compact.strata"
PLE = "Qwen4-35B-A3B-PLE-Q4.gguf"
MTP = "Qwen4-35B-A3B-MTP-ptq-e45bb9529f2e.strata"
DFLASH_PACK = "qwen4-35b-a3b-dflash2.q4_0.pack"
DFLASH_SMALL = "qwen4-35b-a3b-dflash2.q4_0-selq4.pack"
MTP_FILES = ("dense.bin", "dense.txt", "experts.txt")
TOKENIZER_FILES = ("vocab.json", "merges.txt", "token_type.json", "tokenizer.json", "chat_template.jinja")
MAX_CONTEXT = 131072
VRAM_RESERVE_MIB = 1024
RAM_KEEP_GIB = 8


def load_config(path):
    config = json.loads(path.read_text(encoding="utf-8"))
    keys = {"engine", "model", "context", "parallel", "draft", "host", "port", "stateDir", "cacheDir"}
    if not isinstance(config, dict) or config.keys() != keys:
        raise ValueError(f"config must contain exactly: {', '.join(sorted(keys))}")
    if config["model"] != "compact" or config["draft"] not in ("mtp", "dflash2"):
        raise ValueError("supported configuration: model compact and draft mtp or dflash2")
    if type(config["parallel"]) is not int or config["parallel"] != 1:
        raise ValueError("only one inference slot is supported (parallel must be 1)")
    for key, minimum, maximum in (("context", 16, MAX_CONTEXT), ("port", 1, 65535)):
        if type(config[key]) is not int or not minimum <= config[key] <= maximum:
            raise ValueError(f"{key} must be an integer in {minimum}..{maximum}")
    if not isinstance(config["host"], str):
        raise ValueError("host must be a numeric listen address")
    ipaddress.ip_address(config["host"])
    for key in ("engine", "stateDir", "cacheDir"):
        value = config[key]
        if not isinstance(value, str) or not Path(value).is_absolute() or any(c in value for c in "\x00\n\r"):
            raise ValueError(f"{key} must be an absolute path")
        # Resolve directory symlinks before keeping a model or writing runtime state.
        if key != "engine":
            directory = Path(value).resolve()
            if directory == directory.parent or directory.is_relative_to("/nix/store"):
                raise ValueError(f"{key} must be a dedicated directory outside the Nix store")
            config[key] = str(directory)
    if not Path(config["engine"]).is_file() or not os.access(config["engine"], os.X_OK):
        raise ValueError("engine must name an executable file")
    return config


def file_pin(path):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError(f"expected a regular file: {path}")
    with path.open("rb") as stream:
        return [os.fstat(stream.fileno()).st_size, hashlib.file_digest(stream, "sha256").hexdigest()]


def require_pin(path, pin):
    try:
        if path.lstat().st_size == pin[0] and file_pin(path) == pin:
            return
    except FileNotFoundError:
        pass
    raise ValueError(f"missing or failed size/SHA-256 verification: {path}")


def sync_directory(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_json(path, value):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        try:
            json.dump(value, stream, sort_keys=True, indent=2)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)
    sync_directory(path.parent)


def fetch(path, pin, repo, revision, remote_name):
    from strata_control import transfer

    try:
        require_pin(path, pin)
        return
    except ValueError:
        pass
    path.parent.mkdir(parents=True, exist_ok=True)
    partial = path.with_name(path.name + ".part")
    if partial.is_symlink() or (partial.exists() and not partial.is_file()):
        raise ValueError(f"not a regular partial download: {partial}")
    url = f"https://huggingface.co/{repo}/resolve/{revision}/{remote_name}"
    print(f"Preparing {path.name} ({pin[0]:,} bytes)", flush=True)
    transfer.download(url, partial, size=pin[0], sha256=pin[1], what=path.name,
                      say=lambda message: print(message, flush=True))
    require_pin(partial, pin)
    with partial.open("rb") as stream:
        os.fsync(stream.fileno())
    partial.replace(path)
    sync_directory(path.parent)


def source_files(manifest, cache, draft):
    for name, pin in manifest["compact"].items():
        yield cache / "source" / name, pin, manifest["modelRepository"], manifest["modelRevision"], name
    if draft == "mtp":
        yield cache / "source" / MTP, manifest["mtp"][MTP], manifest["modelRepository"], manifest["modelRevision"], MTP
    else:
        for name, pin in manifest["dflash2"].items():
            yield cache / "dflash2-source" / name, pin, manifest["dflash2Repository"], manifest["dflash2Revision"], name


def verify_prepared(directory, required):
    try:
        receipt = directory / "verified.json"
        if directory.is_symlink() or receipt.is_symlink():
            raise ValueError("unexpected symlink")
        pins = json.loads(receipt.read_text(encoding="utf-8"))
        for name in required:
            require_pin(directory / name, pins[name])
    except (OSError, KeyError, TypeError, IndexError, ValueError) as error:
        raise ValueError(f"prepared files in {directory} are missing or damaged: {error}") from error


def publish_prepared(destination, required, convert):
    if destination.exists() or destination.is_symlink():
        try:
            verify_prepared(destination, required)
        except ValueError as error:
            raise ValueError(f"{error}\nMove this damaged prepared directory aside, then rerun --prepare.") from error
        return
    # A converter's work is visible to the server only after the whole directory is ready.
    with tempfile.TemporaryDirectory(prefix=f".{destination.name}-", dir=destination.parent) as working:
        stage = Path(working) / "ready"
        stage.mkdir()
        convert(stage)
        pins = {}
        for name in required:
            item = stage / name
            pins[name] = file_pin(item)
            if not pins[name][0]:
                raise ValueError(f"preparation produced an empty file: {item}")
            with item.open("rb") as stream:
                os.fsync(stream.fileno())
        write_json(stage / "verified.json", pins)
        for (root, _, _) in os.walk(stage, topdown=False):
            sync_directory(root)
        stage.rename(destination)
        sync_directory(destination.parent)


def model_paths(directory):
    from strata_control import qwen4_family

    # Use upstream's main-engine layout both at preparation time and after atomic publication.
    return qwen4_family.main_paths(directory, "Compact")


def prepared_model_files(directory):
    paths = model_paths(directory)
    pack = paths["pack"]
    required = [paths["gguf"], paths["profile"], pack / "index.txt", pack / "dense.bin", pack / "native_experts.txt"]
    required.extend(pack / "tokenizer" / name for name in TOKENIZER_FILES)
    return [p.relative_to(directory).as_posix() for p in required]


def prepare_model(stage, source):
    # Refuse a missing bundled dependency before the upstream helper can try pip.
    import zstandard  # noqa: F401
    import setup
    from strata_control import qwen4_family

    tokens = {name: source / "tokenizer" / name for name in qwen4_family.TOKENIZER_FILES}
    result = setup.qwen4_main_prepare(model_paths(stage), source / MODEL, source / PLE,
                                      tokens, build="Compact")
    if not result["ok"]:
        raise ValueError(result["message"])


def prepare_mtp(stage, source, upstream):
    subprocess.run([sys.executable, str(upstream / "tools" / "qwen4_mtp_strata_rt.py"),
                    "--strata", str(source / MTP), "--out", str(stage)], check=True)


def prepare_dflash(stage, source, manifest, upstream):
    packer = upstream / "tools" / "dflash2_pack.py"
    subprocess.run([sys.executable, str(packer), str(source / "model.safetensors"),
                    str(source / "config.json"), str(stage / DFLASH_PACK), "--q4_0"], check=True)
    require_pin(stage / DFLASH_PACK, manifest["dflash2Packs"][DFLASH_PACK])
    subprocess.run([sys.executable, str(packer), "--convert-selector", str(stage / DFLASH_PACK),
                    str(stage / DFLASH_SMALL)], check=True)
    require_pin(stage / DFLASH_SMALL, manifest["dflash2Packs"][DFLASH_SMALL])


def prepare(config, manifest, cache, upstream):
    for arguments in source_files(manifest, cache, config["draft"]):
        fetch(*arguments)
    source = cache / "source"
    model = cache / "model"
    publish_prepared(model, prepared_model_files(model), lambda stage: prepare_model(stage, source))
    if config["draft"] == "mtp":
        publish_prepared(cache / "mtp", MTP_FILES, lambda stage: prepare_mtp(stage, source, upstream))
    else:
        publish_prepared(cache / "dflash2", (DFLASH_PACK, DFLASH_SMALL),
                         lambda stage: prepare_dflash(stage, cache / "dflash2-source", manifest, upstream))
    print(f"Verified Strata preparation is complete in {cache}", flush=True)


def gpu_for(config):
    from strata_control import qwen4_fit

    nvidia_smi = shutil.which("nvidia-smi") or "/run/current-system/sw/bin/nvidia-smi"
    result = subprocess.run(
        [nvidia_smi, "--query-gpu=index,name,compute_cap,memory.total,memory.free",
         "--format=csv,noheader,nounits"],
        text=True, capture_output=True, check=True, timeout=15,
    )
    rows = list(csv.reader(result.stdout.splitlines(), skipinitialspace=True))
    if len(rows) != 1:
        raise ValueError("this launcher requires exactly one NVIDIA GPU (checked with nvidia-smi)")
    index, name, compute, total, free = rows[0]
    if index != "0" or compute != "7.5" or not any(
        mark in name for mark in ("RTX 20", "Quadro RTX", "TITAN RTX", "Tesla T4", "NVIDIA T4")
    ):
        raise ValueError(f"unsupported GPU: {name} (CUDA {compute}); a Turing card with FP16 tensor cores is required")
    # Upstream lists 6 GiB as the lower bound for Compact. Require that plus the
    # FP16 KV ceiling and the reserve, before the engine's adaptive expert cache.
    kv_bytes = (qwen4_fit.kv_bytes_per_token("fp16") + qwen4_fit.INDEXER_BYTES_PER_TOKEN) * config["context"]
    kv_mib = (kv_bytes + (1 << 20) - 1) >> 20
    minimum_free = 6144 + kv_mib + VRAM_RESERVE_MIB
    if int(free) < minimum_free:
        raise ValueError(f"{name} has {free} MiB free; need at least {minimum_free} MiB for this profile")
    return int(total)


def probe_engine(engine):
    result = subprocess.run([engine, "--build-info"], text=True, capture_output=True,
                            check=True, timeout=15)
    info = json.loads(result.stdout)
    # The main engine has an independent version from the Terminal release.
    if (info.get("backend"), info.get("geometry"), info.get("version")) != ("cuda", "q4_lite", "0.1.98"):
        raise ValueError("expected the pinned CUDA main Strata engine with q4_lite geometry")


def native_config(config, manifest, cache, total_vram):
    from strata_control import drafting, qwen4_family

    use_mtp = config["draft"] == "mtp"
    paths = model_paths(cache / "model")
    vocab = drafting.shipped_vocab("cjk")
    require_pin(vocab, manifest["draftVocab"])
    args = qwen4_family.main_engine_args(paths, cache / "source" / PLE, ctx=config["context"],
                                       kv="fp16", build="Compact", backend="cuda",
                                       mtp_rt=(cache / "mtp") if use_mtp else None)
    if use_mtp:
        args += ["--mtp-draft-vocab", str(vocab)]
    else:
        engine = config["engine"]
        if not drafting.engine_reads_qwen4_dflash2(engine) or drafting.engine_form(engine) != drafting.FORM_FILE:
            raise ValueError("the CUDA engine does not support standalone Qwen4 DFlash2")
        name = DFLASH_SMALL if total_vram <= 12288 else DFLASH_PACK
        if name == DFLASH_SMALL and not drafting.qwen4_engine_reads_selq4(engine):
            raise ValueError("the CUDA engine cannot read the smaller DFlash2 selector pack required on this GPU")
        pack = cache / "dflash2" / name
        require_pin(pack, manifest["dflash2Packs"][name])
        spec = args.index("--spec")
        del args[spec:spec + 2]
        args += drafting.engine_flags(pack, vocab, drafting.FORM_FILE, tap=drafting.QWEN4_TAP, engine=engine)
    # Smaller prompt chunks on sm_75; the upstream deterministic path reserves
    # GPU overflow slots for experts that aren't in the VRAM cache.
    args[args.index("--prefill") + 1] = "1024"
    args += ["--vram-reserve-mib", str(VRAM_RESERVE_MIB), "--ram-keep-gib", str(RAM_KEEP_GIB),
             "--deterministic", "--pcie-frac", "1", "--cpu-experts", "0", "--conversation-cache-mib", "0"]
    return {
        "exe": config["engine"],
        "cwd": config["stateDir"],
        "args": args,
        "args_written": args,
        "tokenizer": str(paths["pack"] / "tokenizer"),
        "model_name": qwen4_family.model_key("Compact"),
        "arch": qwen4_family.ARCH,
        "backend": "cuda",
        "host": config["host"],
        "port": config["port"],
        "gpu": 0,
        "parallel": 1,
        "log": str(Path(config["stateDir"]) / "engine.log"),
        "drafting": "manual",
        "env": {
            # Use FP16 tensor-core operations for BF16 operands on sm_75.
            "STRATA_BF16_TC": "1",
            "STRATA_PREFILL_CPU_SHARE": "0",
            "STRATA_MTP_KEEP": "1",
        },
    }


def serve(config, manifest, cache, lock):
    try:
        for path, pin, *_ in source_files(manifest, cache, config["draft"]):
            require_pin(path, pin)
        model = cache / "model"
        verify_prepared(model, prepared_model_files(model))
        if config["draft"] == "mtp":
            verify_prepared(cache / "mtp", MTP_FILES)
        else:
            verify_prepared(cache / "dflash2", (DFLASH_PACK, DFLASH_SMALL))
    except ValueError as error:
        raise ValueError(f"{error}\nRun this launcher with --prepare (strata-prepare.service) first.") from error
    probe_engine(config["engine"])
    run_config = native_config(config, manifest, cache, gpu_for(config))
    config_path = Path(config["stateDir"]) / "run.json"
    write_json(config_path, run_config)
    os.chdir(config["stateDir"])
    # Keep the cache locked until the upstream server exits, even across exec.
    os.set_inheritable(lock.fileno(), True)
    os.execv(sys.executable, [sys.executable, "-B", "-m", "serve.server", "--engine", "strata",
                              "--config", str(config_path), "--port", str(config["port"]), "--offline"])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path)
    parser.add_argument("--prepare", action="store_true", help="download and prepare only; do not start the server")
    options = parser.parse_args(argv)
    os.umask(0o077)
    os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
    # Both modes run only the pinned Python source and the pinned conversion tools.
    for key in tuple(os.environ):
        if key.startswith("Q4S_") or key in ("STRATA_CONTROL_INSTALL", "STRATA_INSTALL_DIR"):
            del os.environ[key]
    if options.prepare:
        os.environ.pop("STRATA_NO_ACQUIRE", None)
    else:
        os.environ.update(STRATA_NO_ACQUIRE="1", STRATA_OFFLINE="1", HF_HUB_OFFLINE="1", STRATA_NO_PRESET="1")
    try:
        config = load_config(options.config)
        manifest_bytes = MANIFEST_FILE.read_bytes()
        manifest = json.loads(manifest_bytes)
        from strata_control import qwen4_family
        upstream = Path(qwen4_family.__file__).resolve().parents[1]
        commit = upstream / "COMMIT"
        if commit.exists() and commit.read_text(encoding="utf-8").strip() != manifest["strataSource"]:
            raise ValueError("the installed Terminal source differs from the model manifest's Strata pin")
        cache_key = hashlib.sha256(manifest_bytes).hexdigest()[:16]
        cache = Path(config["cacheDir"]) / f"qwen4-compact-{cache_key}"
        cache.mkdir(parents=True, exist_ok=True)
        if cache.is_symlink():
            raise ValueError(f"cache generation must be a regular directory: {cache}")
        state = Path(config["stateDir"])
        state.mkdir(parents=True, exist_ok=True)
        os.environ.update(HOME=str(state), XDG_CACHE_HOME=config["cacheDir"], XDG_CONFIG_HOME=str(state))
        # Serialize serving and preparation, including access to the resumable partial files.
        fd = os.open(cache / ".lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "r+") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as error:
                raise ValueError("another Strata process already holds the cache lock") from error
            if options.prepare:
                prepare(config, manifest, cache, upstream)
            else:
                serve(config, manifest, cache, lock)
    except (OSError, RuntimeError, subprocess.SubprocessError, ValueError, ImportError) as error:
        print(f"strata: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    def interrupt(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupt)
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
