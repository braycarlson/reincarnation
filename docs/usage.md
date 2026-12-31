# Usage

This page describes how to update a program from its GitHub releases and how to publish a signed release.

`update` compares the version of the program with the latest release on GitHub. If the release is newer, `update` replaces the executable and `relaunch` starts the new version:

```zig
const reincarnation = @import("reincarnation");

const settings: reincarnation.Settings = .{
    .key = "98d6f1aedd8c245063acbe6402c1789ff2eaf0df98290be8c2b79db80bb56b4d",
    .name = "demo",
    .releases = "https://github.com/owner/demo/releases",
    .version = "1.0.0",
};

const program = try allocator.create(reincarnation.Program);
defer allocator.destroy(program);

try program.init(io, &settings, .{});

switch (try program.update()) {
    .current => {},
    .installed => return program.relaunch(&.{}),
}
```

Allocate the `Program` on the heap, as in the example, because it requires about 4 MB. A download does not have a timeout. Call `update` from a thread that can block and has a stack of at least 1 MiB.

## Version Check

Before the executable is replaced, the new version is started with the argument `--update-probe`. It must print its version and exit with status 0. If this check fails, the installed version is not replaced.

Handle this argument first in `main`:

```zig
if (std.mem.eql(u8, arguments[1], reincarnation.probe_argument)) {
    try std.Io.File.stdout().writeStreamingAll(init.io, settings.version ++ "\n");

    return 0;
}
```

The complete program is in `examples/update.zig`.

## Publish a Release

Generate a key pair once, and do not commit `signing.pem` to the repository. The second command prints the public key for the `key` setting:

```sh
openssl genpkey -algorithm ed25519 -out signing.pem
openssl pkey -in signing.pem -pubout -outform DER | tail -c 32 | od -An -tx1 | tr -d ' \n'
```

The tag of a release is its version, such as `v1.2.0`. Pre-releases are ignored. A release must contain the following files:

| File | Description |
|---|---|
| `demo-v1.2.0-x86_64-linux.tar.gz` | The archive for Linux, with the program at `demo-v1.2.0-x86_64-linux/demo`. |
| `demo-v1.2.0-x86_64-windows.zip` | The archive for Windows, with the program at `demo-v1.2.0-x86_64-windows/demo.exe`. |
| `SHA256SUMS` | The checksums of the archives. |
| `SHA256SUMS.sig` | The signature of `SHA256SUMS`. |

Generate the checksums and the signature in the directory that contains the archives:

```sh
sha256sum -- * > SHA256SUMS
openssl pkeyutl -sign -rawin -inkey signing.pem -in SHA256SUMS -out SHA256SUMS.sig
```

## Errors

| Error | Description |
|---|---|
| `SettingsError` | A setting is invalid, such as the key or the version. |
| `TransportError` | The connection failed, or the server returned an unexpected response. |
| `ReleaseError` | The release is invalid. The signature does not match, a file is missing or the new version did not start. |
| `CapacityError` | The download or the program exceeds a limit in `reincarnation.limits`. |
| `InstallError` | The program could not be replaced or restarted. |

`program.diagnostic` contains the URL and the HTTP status of the last request.
