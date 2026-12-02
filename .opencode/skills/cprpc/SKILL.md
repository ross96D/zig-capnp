---
name: CPRPC
description: Load this skill to write, read or debug a Cap'n Proto RPC flow: authoring .cprpc files, explaining failing tests, or interpreting diagrams.
---

# CPRPC

## Minimal working example

```cprpc
flow pipelining {
  meta { spec: "v1" }                    # optional; absent means v1
  party client
  party server

  bootstrap q0 client -> server          # opens q0, owned by client
  # No return yet: @q0 is the promised root; this call is I101.
  call q1 client -> server @q0.echo(text: "ping")
  # Pipeline through q1's future result field `cap'; last segment is method.
  call q2 client -> server @q1.ret.cap.ping()

  return q0 server -> client ()          # bootstrap root, not a struct
  # Naming @echoCap in a return field binds it; supplier server.
  return q1 server -> client (text: "ping", cap: @echoCap)
  return q2 server -> client ()

  # Close in reverse dependency order: q2, q1, q0.
  finish q2 client -> server
  # release defaults true: finish q1 releases @echoCap.
  finish q1 client -> server
  finish q0 client -> server
}
```

## Rules that bite

|Rule|Failure mode|
|---|---|
|`A -> B`: A sends, B receives; responses reverse|wrong direction: E403/E404|
|Question opens `bootstrap`/`call`, answers `return`/`error`/`canceled`, closes after answer + `finish`|reuse before both: E406; gap: W103|
|`@qN...` before `return qN` is pipelining (I101), legal after opening|before opening: E420|
|`bootstrap` binds no name; root is `@q0`; names bind in `host`, unbound return fields, unbound resolve RHS|`@boot` after bootstrap: E407|
|Already-bound name in a return field or resolve RHS is a legal reference; `host` always binds|second `host`: E408; never-bound reference: E407|
|Non-call field path needs `.ret`: `@q0.ret.f`; call target's last segment is the method|`@q0.f`: E409; target lacks method: E201|
|Named capref takes no segment outside a call target|`release/resolve/drop @name.x`: E210|
|`release qN` only for a bootstrap answer|call answer: E415; `release @field` instead|
|`finish` is caller-to-callee; before a return it cancels (I102)|callee sends it: E404|
|`resultsTo: self` needs `resultsElsewhere` (E411); `takeFrom: qM` needs qM's call to use `resultsTo: self` (E410)|plain return; missing option|
|`~` is concurrency with the immediately preceding event only|first event: E303|
|`abort` closes questions between its two parties|lifecycle/return-body skipped (E401/E402/E404/E405/E406, E410/E411/E416, I101/I102, W103, answer E403); pipeline/resolve/release checks run|
|`resolve`: target answered or bound; supplier sends it, once only|else E403/E407/E413|
|Reserved spellings may not be party names, but may name flow/group/meta/field/option|`party release`: E204|
|One item per logical line; wrap only inside unclosed `{`, `(` or `[`|two items on a line: E201|
|Level 3/4: `provide`, `accept`, `join`, `resultsTo: thirdParty`, accept/provide disembargo|rejected: E412; proxy instead|

## Tokens and values

|Token|Form|Gotcha|
|---|---|---|
|`ident`|`[A-Za-z_][A-Za-z0-9_]*`|keywords are contextual|
|`qid`|`q`+digits|no leading zero except `q0`; max 4294967295|
|`capref`|`@`(`qid`\|`ident`)(`.` `ident`)*|qid-shaped first segment is never a name|
|`string`/`bytes`|one-line `"..."`; `x"hex"`|escapes `\" \\ \n \t \r \u{HEX}`; even hex digits|
|`number`/comment|`-?digits(.digits)?([eE][+-]?digits)?`; `#` to newline|no `+`, `.5`, `5.`; no block comments|

Values: `"s"`, `42`, `-7`, `3.5`, `1e9`, `true`, `false`, `null`, `void`, `x"00ff"`, `[1, 2]`, `(a: 1, b: "x")`, `@cap`. Structs allow one trailing comma, reject duplicate fields (E209); lists do not. No schema/type checking.

Options: `call resultsTo: caller|self|thirdParty` (default caller; thirdParty is E412); `return releaseParams: true|false` (default true); `finish release: true|false` (default true); `release count: N` (default 1, 32-bit positive); `disembargo mode: sender|receiver` (required), `id: N` (uint32, default 0). Bare option means `true`; commas optional. Other keys E418, duplicates E419, bad values E417 (count E414).

## Grammar

`party` below declares; inside events read `partyRef = ident`. `capref = "@" ( qid | ident ) { "." ident }`. `bool = "true" | "false"`.

```ebnf
file={flow}; flow="flow" ident "{"{item}"}";
item=meta|party|group|event;
meta="meta" "{"{ident ":" value}"}";
party="party" ident [":" label]; label=string|ident;
group="group" label "{"{item}"}";
event=["~"] eventBody;
eventBody=bootstrap|call|ret|errorE|canceled|finishE|resolveE|releaseE
         |disembargoE|abortE|unimplementedE|noteE|dropE|hostE;
bootstrap="bootstrap" qid party "->" party;
call="call" qid party "->" party capref "(" [structBody] ")" [opts];
ret="return" qid party "->" party retBody [opts];
retBody="(" [structBody] ")"|"takeFrom" ":" qid|"resultsElsewhere";
errorE="error" qid party "->" party "(" ident ")" string;
canceled="canceled" qid party "->" party;
finishE="finish" qid party "->" party [opts];
resolveE="resolve" capref party "->" party (capref|"error" "(" ident ")" string);
releaseE="release" (qid|capref) party "->" party [opts];
disembargoE="disembargo" capref party "->" party [opts];
abortE="abort" party "->" party string;
unimplementedE="unimplemented" party "->" party;
noteE="note" party string;
dropE="drop" party capref;
hostE="host" party capref;
opts=[opt {[","] opt}];
opt=ident [":" (value|ident)];
structBody=field {"," field} [","]; field=ident ":" value;
value=string|number|bool|"null"|"void"|"[" [value {"," value}] "]"
     |"(" [structBody] ")"|bytes|caprefValue;
caprefValue=capref;
```

## Events

|Kind|Syntax|Wire message|Meaning|
|---|---|---|---|
|bootstrap|`bootstrap qN A->B`|`Bootstrap`|opens qN; root is B's bootstrap cap|
|call|`call qN A->B @t(params) [opts]`|`Call`|opens qN; last target segment is method|
|return|`return qN B->A (fields) [opts]`, `takeFrom: qM`, `resultsElsewhere`|`Return`|answers qN; variants; binds cap names|
|error|`error qN B->A (type) "msg"`|`Return{exception}`|answers; type `failed`/`overloaded`/`disconnected`/`unimplemented`|
|canceled|`canceled qN B->A`|`Return{canceled}`|answers a finish-first question|
|finish|`finish qN A->B [release: false]`|`Finish`|closes entry; cancels if unanswered|
|resolve|`resolve @p A->B @cap` or `error (t) "m"`|`Resolve`|supplier replaces a promise|
|release|`release qN\|@cap A->B [count: N]`|`Release`|importer decrements exporter|
|disembargo|`disembargo @p A->B mode: sender\|receiver [id: N]`|`Disembargo`|sender/receiver loopback pair|
|abort|`abort A->B "msg"`|`Abort`|closes questions A↔B|
|unimplemented|`unimplemented A->B`|`Unimplemented`|level-0 echo; no question effect|
|note|`note A "text"`|none|timeline annotation|
|drop|`drop A @cap`|none|local reference decrement|
|host|`host A @name`|none|binds `@name` supplied by A|

## Diagnostics

E invalid; W warning; I info (hidden by `check` unless `--verbose`).

|Code|Cause|Fix|
|---|---|---|
|E101|unterminated string|close quote; newline `\n`|
|E102|bad escape|use `\" \\ \n \t \r \u{HEX}`|
|E103|invalid code point|remove or quote|
|E104|malformed qid|`q0` or `q`+nonzero digits, max 4294967295|
|E105|odd hex digits|pad to even|
|E106|non-hex byte|use `0-9 a-f A-F`|
|E201|unexpected token; bad host target|supply expected; `host A @name`|
|E202|unclosed `{`|add `}`|
|E203|unknown event keyword|use valid kind; level 3/4 is E412|
|E204|reserved party name|rename party|
|E205|no flow|add flow|
|E206|duplicate flow name|rename one|
|E207|EOF inside construct|complete it|
|E208|malformed option|`name` or `name: value`|
|E209|duplicate struct field|keep one|
|E210|named capref segment outside call|write `@name`|
|E301|unknown party|declare or fix spelling|
|E302|duplicate party|rename/remove|
|E303|`~` on first event|remove or move event|
|W101|party unused|remove or use|
|W102|unknown meta key|accept (preserved) or use known|
|E401|question never opened|open it or fix qid|
|E402|second answer|keep one|
|E403|direction mismatch; resolve not from supplier|swap parties; supplier resolves|
|E404|finish by non-opener|caller-to-callee|
|E405|already finished|remove duplicate|
|E406|qid reused while open|fresh qid or close|
|E407|cap used before bound; early resolve|bind first; resolve after return|
|E408|`host` of an already-bound name|fresh name; return/resolve reuse is a reference|
|E409|pipeline field absent|fix field or return|
|E410|`takeFrom` without `resultsTo: self`|add option or drop `takeFrom`|
|E411|plain return for self-directed call|`resultsElsewhere`|
|E412|level-3/4 feature|proxy explicitly|
|E413|promise resolved twice|resolve once|
|E414|bad release count|integer 1..4294967295|
|E415|not a capability; release call answer|target cap field; `release @field`|
|E416|`resultsElsewhere` without non-caller `resultsTo`|add `resultsTo: self`|
|E417|invalid/missing value|use listed value|
|E418|option invalid on kind|remove or change kind|
|E419|duplicate option|keep one|
|E420|pipeline ref before opening|move after `bootstrap`/`call`|
|E421|release receiver not exporter|send to binding's supplier|
|E422|unmatched disembargo echo|match target, id, reversed parties|
|W103|question open at end|answer/finish, or scoped `abort`|
|I101|pipelined call before return|none; the optimisation|
|I102|finish before return|none; cancellation|
|I103|resolve crosses parties|none; consider embargo|

## Recipe: failing RPC test to flow

1. List parties (client, server, middlemen, backends); declare each once; `host` local caps.
2. Transcript order from test, logs or breakpoints; one event per line; `A -> B` = sender to receiver.
3. Number questions in opening order; responses reverse; `finish` is caller-to-callee.
4. Name caps at first binding (`host`, unbound return field, unbound resolve RHS), never params; later return/resolve uses are references.
5. Mark pipelines (`@qN` before `return qN`); add a sender/receiver `disembargo` pair if the path shortens; mark races with `~`.
6. `check --verbose`, fix codes, `fmt --write`; exit 0 = no errors.
7. Visualize: `app/build/linux/x64/release/bundle/cprpc_visualizer flow.cprpc --step N --select N`.

## Checking your work

```sh
cprpc check flow.cprpc                 # after dart pub global activate --source path packages/cprpc
dart run packages/cprpc/bin/cprpc.dart check flow.cprpc
dart run packages/cprpc/bin/cprpc.dart check --format json --verbose flow.cprpc
dart run packages/cprpc/bin/cprpc.dart fmt flow.cprpc --write
dart run packages/cprpc/bin/cprpc.dart json --pretty flow.cprpc
app/build/linux/x64/release/bundle/cprpc_visualizer flow.cprpc --step N --select N
```

Exit: `check` 0 no errors/1 errors/2 usage-I/O; `json` 0 parsed/1 parse errors/2 usage-I/O; `fmt` 0 formatted (validation errors fine)/1 parse errors/2 usage-I/O. `-` is stdin; `--format json` emits `{files, summary}`, `--quiet` drops it; `fmt` takes one file, `check`/`json` several.

Specification: `docs/LANGUAGE.md`.
