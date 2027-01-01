# bloodytoml

Read, query, decode, edit, format, and emit TOML 1.1 and strict TOML 1.0 in Blood with zero dependencies and zero permissions.

## Quick start

Create a Blood app (`blood new my-app`), add `bloodytoml` (see [Install](#install)), and replace `my-app/main.blood` with:

```blood
namespace my_app

@derive(std.Json, Show)
priv struct Server {
    pub host: str
    pub port: u64
}

pub fn main() needs { std.sys.Stdio } fails { bloodytoml.Error, std.sys.IoError } {
    let text = "# Where to listen.\n[server]\nhost = \"127.0.0.1\"\nport = 8080\n"
    let doc = bloodytoml.parse(text)?
    let server: Server = doc.root().need_table("server")?.decode<Server>()?
    std.sys.Stdio.write_out("${server.host}:${server.port}\n")?
}
```

Run it from your app folder:

```sh
blood run
```

Output:

```text
127.0.0.1:8080
```

## Install

In your Blood app folder, add `bloodytoml`:

```sh
blood pkg add github:bitblood/bloodytoml@v0.1.0 --name bloodytoml --path pkg/bloodytoml
```

`bloodytoml` declares `deps: []` and `caps: []`. It adds no transitive dependencies and asks for no filesystem, network, clock, or environment permissions.

## Change an input and handle a failure

Change `port = 8080` to `port = 9090` in `main.blood`, and `blood run` prints:

```text
127.0.0.1:9090
```

If the input has an invalid value, `bloodytoml.parse` fails with a typed `bloodytoml.Error` containing the 1-based line, column, byte offset, and key path:

```blood
let res = try bloodytoml.parse("[server]\nport = \"not-a-number\"\n")
if res is .Ok(doc) {
    let port_res = try doc.root().need_u64("server.port")
    if port_res is .Err(err) {
        // line 2, column 8: `server.port`: expected an integer, found a string
        std.sys.Stdio.write_out("${err}\n")?
    }
}
```

Fix the value in TOML to an unsigned integer (`port = 8080`) or handle `.WrongType` / `.Missing` explicitly.

## Querying and zero-copy reading

`parse`, `decode`, and `Doc.parse_into` accept `str` or `[u8]`:

```blood
let doc = bloodytoml.parse("[server]\nhost = \"localhost\"\nport = 8080\n")?
let host = doc.root().str_or("server.host", "0.0.0.0")?
let port = doc.root().opt_u64("server.port")?
```

- `Doc.new()` + `doc.parse_into(bytes)` reuses memory across documents without reallocating once warmed.
- `Scratch.new()` + `scratch.parse_view(bytes)` parses without copying the input bytes; the returned `Node` borrows both `scratch` and `bytes`.
- Pass `bloodytoml.Options { spec: .V1_0 }` for strict TOML 1.0 (refuses TOML 1.1 features such as multiline inline tables, trailing commas in inline tables, and UTF-8 BOM with `.NeedsNewerSpec`).

## Editing while keeping comments

`Editor` changes one value at a time and leaves all comments, formatting, and untouched bytes intact. A failing edit leaves the text unchanged:

```blood
let editor = bloodytoml.Editor.open("# App settings\n[server]\nport = 8080 # default\n")?
editor.set("server.port", .Int { value: 9090 })?
let updated = editor.text()
```

`updated` preserves `# App settings` and `# default`, changing only `8080` to `9090`.

## Formatting, emitting, and JSON

- `bloodytoml.format(text)` tidies whitespace, blank lines, key quoting, and long arrays while preserving every value, comment, and order. Formatting twice produces the same text.
- `bloodytoml.emit(table)` / `doc.emit()` writes valid TOML 1.0 that round-trips back to the exact same `Table`.
- `bloodytoml.encode(value)` serializes any `@derive(std.Json)` struct to TOML 1.0.
- `doc.to_json()` and `bloodytoml.Value.from_json(text)` convert to and from strict RFC 8259 JSON.

## Limits

Default `bloodytoml.Options` bounds untrusted inputs before allocating memory:

- `max_input_bytes`: `268_435_456` (256 MiB; hard-capped at 1 GiB)
- `max_depth`: `128` nested tables/arrays
- `max_nodes`: `1_000_000` values, arrays, and tables
- `hash_seed`: `0` by default — pass a random seed when parsing untrusted keys; adversarial key collisions fail with `.LookalikeKeys`

## Testkit

`pkg/bloodytoml-testkit` (`bloodytoml_testkit`, `caps: []`) provides reusable TOML 1.0/1.1 fixtures, a spec-bound `Harness`, diagnostic assertions, and uniform contract checks for tests (`test_deps`).

## License

[Apache License 2.0](LICENSE)
