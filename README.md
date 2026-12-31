# reincarnation

<p align="center">
    <em>A library for updating a Zig program from its signed GitHub releases.</em>
</p>

<p align="center">
    <a href="build.zig.zon"><img alt="zig" src="https://img.shields.io/badge/zig-0.17.1%2B-blue.svg?style=flat-square"></a>
    <a href="docs/usage.md"><img alt="platform" src="https://img.shields.io/badge/platform-windows%20%7C%20linux-blue.svg?style=flat-square"></a>
    <a href="LICENSE"><img alt="license" src="https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square"></a>
</p>

<p align="center">
    <a href="docs/usage.md"><strong>Documentation</strong></a>
</p>

<br>

reincarnation checks the GitHub releases of a program for a newer version and replaces the executable in place. The release is verified against an Ed25519 public key that is compiled into the program. The new version is also started once before the replacement to confirm that it runs. The program can then relaunch itself.
