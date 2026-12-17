"""Load only the patched Hermes modules from the sealed Python environment."""

import sys
from importlib.util import spec_from_file_location
from pathlib import Path


class LocalFixes:
    directory = Path(__file__).parent
    modules = {
        "hermes_cli.left_core_migration.homes": "left_core_homes.py",
        "terminal_backends.process_registry": "process_registry.py",
        "terminal_backends.process_registry_env_log": "process_registry_env_log.py",
    }

    def find_spec(self, fullname, path=None, target=None):
        filename = self.modules.get(fullname)
        if filename is not None:
            return spec_from_file_location(fullname, self.directory / filename)


sys.meta_path.insert(0, LocalFixes())
