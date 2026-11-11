"""Build hook: put supported-formats.json inside the package at build time.

The one source file is python/supported-formats.json (the CI check reads it there). build_py copies it to
opentideconstants/supported-formats.json in the wheel; MANIFEST.in puts it at the root of the sdist, so a
wheel built from the sdist gets it the same way. No symbolic link, so a Windows checkout works too.
"""
from pathlib import Path
import tarfile

from setuptools import setup
from setuptools.command.build_py import build_py
from setuptools.command.sdist import sdist

HERE = Path(__file__).resolve().parent


class BuildPyWithSupportedFormats(build_py):
    def run(self):
        super().run()
        dest = Path(self.build_lib) / "opentideconstants"
        self.mkpath(str(dest))
        self.copy_file(str(HERE / "supported-formats.json"), str(dest / "supported-formats.json"))


class SdistWithPortableOwnership(sdist):
    @staticmethod
    def _archive_owner(member):
        member.uid = member.gid = 0
        member.uname = member.gname = ""
        member.pax_headers = {
            key: value for key, value in member.pax_headers.items()
            if key not in ("uid", "gid", "uname", "gname")
        }
        return member

    def make_archive(self, base_name, format, root_dir=None, base_dir=None, owner=None, group=None):
        if format != "gztar":
            return super().make_archive(base_name, format, root_dir, base_dir, owner, group)
        archive_name = base_name + ".tar.gz"
        self.mkpath(str(Path(archive_name).parent))
        relative = base_dir or "."
        with tarfile.open(archive_name, "w|gz") as archive:
            archive.add(str(Path(root_dir or ".") / relative), arcname=relative, filter=self._archive_owner)
        return archive_name


setup(cmdclass={"build_py": BuildPyWithSupportedFormats, "sdist": SdistWithPortableOwnership})
