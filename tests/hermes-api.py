"""Check Hermes Webapp and API wiring without building, decrypting, or calling a live service."""

import argparse
import json
from pathlib import Path
import re
import subprocess


root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--package", type=Path, help="check the Webapp assets in an already-built Hermes package")
args = parser.parse_args()

oc = json.loads((root / "hjem/configs/opencode.json").read_text())
provider = oc["providers"]["hermes"]
assert provider["env"] == ["HERMES_API_KEY"]
assert provider["package"] == "@opencode/ai/providers/openai-compatible"
assert provider["settings"] == {"baseURL": "https://api.hermes.basn.se/v1"}
assert provider["models"]["hermes-agent"]["capabilities"] == {
    "tools": False, "input": ["text"], "output": ["text"]
}
agent = oc["agents"]["hermes"]
assert agent["mode"] == "subagent"
assert agent["model"] == "hermes/hermes-agent"
assert agent["permissions"] == [{"action": "*", "resource": "*", "effect": "deny"}]
astra = oc["agent"]["astra-orchestrator"]
assert "Delegate to hermes only when the user explicitly requests remote Hermes work" in astra["prompt"]

expression = r'''
let
  f = builtins.getFlake (toString ./.);
  h = f.nixosConfigurations.hermes.config;
  s = f.nixosConfigurations.services.config;
  b = f.nixosConfigurations.battlestation.config;
  v = s.services.nginx.virtualHosts."api.hermes.basn.se";
  w = s.services.nginx.virtualHosts."hermes.basn.se";
  hermes = h.services.hermes-agent;
in {
  api = hermes.settings.platforms.api_server;
  approvals = hermes.settings.approvals;
  webapp = hermes.settings.webapp;
  dashboardSettings = hermes.settings.dashboard;
  multiplex = hermes.settings.gateway.multiplex_profiles;
  backendMode = hermes.backend.mode;
  inherit (hermes) stateDir workingDirectory;
  stateMount = { inherit (h.fileSystems.${hermes.stateDir}) device fsType neededForBoot; };
  inherit (h.systemd.services.hermes-agent.environment) HERMES_HOME;
  services = builtins.attrNames h.systemd.services;
  auditUnits = h.basn.hermesAudit.units;
  imageConsumers = h.systemd.services.hermes-terminal-image.requiredBy;
  firewall = h.networking.firewall.extraInputRules;
  ports = h.networking.firewall.allowedTCPPorts;
  apiVhost = {
    inherit (v) enableACME forceSSL;
    locations = builtins.mapAttrs (name: location:
      if name == "/" then { inherit (location) return; }
      else { inherit (location) proxyPass extraConfig; }
    ) v.locations;
  };
  webappVhost = {
    inherit (w) enableACME forceSSL;
    locations = builtins.mapAttrs (name: location:
      if name == "/" then {
        inherit (location) proxyPass proxyWebsockets recommendedProxySettings extraConfig;
      } else { inherit (location) return; }
    ) w.locations;
  };
  dns = s.services.blocky.settings.customDNS.mapping."api.hermes.basn.se";
  hermesEnv = h.systemd.services.hermes-agent.serviceConfig.EnvironmentFile;
  hermesSecret = { inherit (h.sops.secrets.hermes-env) mode path restartUnits; };
  clientSecret = { inherit (b.sops.secrets.opencode-mcp-env) mode; };
}
'''
cfg = json.loads(subprocess.check_output(
    [
        "nix", "eval", "--json", "--impure", "--option", "allow-import-from-derivation", "false",
        "--no-update-lock-file", "--no-write-lock-file", "--expr", expression,
    ],
    cwd=root,
))
assert cfg["api"] == {"enabled": True, "extra": {
    "host": "10.1.1.10", "port": 8642, "model_name": "hermes-agent",
    "tool_progress_events": False,
}}
assert cfg["approvals"]["mode"] == "manual"
assert cfg["approvals"]["unattended_mode"] == "deny"
for port in (8642, 9119):
    assert f"ip saddr 10.1.1.8 tcp dport {port} accept" in cfg["firewall"]
    assert port not in cfg["ports"]
vhost = cfg["apiVhost"]
assert vhost["enableACME"] and vhost["forceSSL"]
assert set(vhost["locations"]) == {"/", "= /v1/models", "= /v1/chat/completions"}
assert vhost["locations"]["/"]["return"] == "404"
for route in ("= /v1/models", "= /v1/chat/completions"):
    location = vhost["locations"][route]
    assert location["proxyPass"] == "http://10.1.1.10:8642"
    assert "proxy_set_header Authorization $http_authorization;" in location["extraConfig"]
    assert "auth_request" not in location["extraConfig"]
chat = vhost["locations"]["= /v1/chat/completions"]["extraConfig"]
for setting in ("proxy_buffering off;", "proxy_read_timeout 3600s;", "proxy_send_timeout 3600s;"):
    assert setting in chat
assert cfg["webapp"] == {
    "enabled": True, "host": "10.1.1.10", "port": 9119, "public_url": "https://hermes.basn.se",
}
assert cfg["dashboardSettings"] == {
    "public_url": "",
    "trusted_proxies": ["10.1.1.8"],
    "oauth": {
        "provider": "self-hosted",
        "self_hosted": {
            "issuer": "https://auth.basn.se/application/o/hermes/",
            "client_id": "hermes-dashboard",
            "scopes": "openid profile email offline_access",
        },
    },
}
assert cfg["multiplex"] and cfg["backendMode"] == "none"
assert cfg["stateDir"] == "/var/lib/hermes"
assert cfg["stateMount"] == {"device": "osdisk/hermes", "fsType": "zfs", "neededForBoot": True}
assert cfg["workingDirectory"] == "/var/lib/hermes/workspace"
assert cfg["HERMES_HOME"] == "/var/lib/hermes/.hermes"
assert "hermes-agent" in cfg["services"]
assert {"hermes-dashboard", "hermes-backend"}.isdisjoint(cfg["services"])
assert "hermes-dashboard.service" not in cfg["auditUnits"]
assert cfg["imageConsumers"] == cfg["hermesSecret"]["restartUnits"] == ["hermes-agent.service"]
webapp_vhost = cfg["webappVhost"]
assert webapp_vhost["enableACME"] and webapp_vhost["forceSSL"]
locations = webapp_vhost["locations"]
assert locations["= /api/host-terminal"]["return"] == "404"
assert locations["~ ^/api/relay/[^/]+/api/host-terminal/?$"]["return"] == "404"
webapp_proxy = locations["/"]
assert webapp_proxy["proxyPass"] == "http://10.1.1.10:9119"
assert webapp_proxy["proxyWebsockets"] and not webapp_proxy["recommendedProxySettings"]
for setting in (
    "proxy_set_header Host $host;",
    "proxy_set_header X-Forwarded-Host $host;",
    "proxy_set_header X-Forwarded-Proto $scheme;",
    "proxy_set_header X-Forwarded-For $remote_addr;",
    'proxy_set_header X-Forwarded-Prefix "";',
    "proxy_read_timeout 3600s;",
    "proxy_send_timeout 3600s;",
):
    assert setting in webapp_proxy["extraConfig"]
assert "proxy_set_header Origin" not in webapp_proxy["extraConfig"]
assert cfg["dns"] == "10.1.1.8"
assert cfg["hermesSecret"]["mode"] == cfg["clientSecret"]["mode"] == "0400"
assert cfg["hermesEnv"] == cfg["hermesSecret"]["path"]
print("Hermes Webapp and API wiring checks passed")

if args.package is not None:
    package = args.package.resolve()
    command_map = json.loads((package / "command-map.json").read_text())
    pin = json.loads((root / "flake.lock").read_text())["nodes"]["hermes-agent"]["locked"]["rev"]
    assert command_map["env"]["HERMES_REVISION"] == pin
    bundle = Path(command_map["env"]["HERMES_WEBAPP_DIST"])
    assert bundle.samefile(package / "share/hermes-agent/webapp_dist")
    assert "HERMES_WEBAPP_DIST=" in (package / "bin/hermes").read_text()
    scripts = re.findall(r'<script\b[^>]*\bsrc="\./(assets/[^"]+\.js)"', (bundle / "index.html").read_text())
    assert scripts and all((bundle / script).stat().st_size > 0 for script in scripts)
    assert (bundle / "renderer-manifest.json").is_file()
    print("Previously built Hermes package contains the Webapp HTML and renderer assets")
