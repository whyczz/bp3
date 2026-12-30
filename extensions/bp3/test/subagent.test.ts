import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  buildChildEnv,
  buildPiSpawnArgs,
  computeBriefDigest,
  createPiJsonLineParser,
  parsePiJsonLines,
  parseSubagentDepth,
  resolveTierModel,
  STRIPPED_CHILD_ENV_KEYS,
  verifyBriefDigest,
} from "../tiers.ts";

import { bindWriter, revalidateWriter } from "../subagent.ts";

const writer = {quest:"q", node:"n", base:"a".repeat(40), path:"src/a.ts"};
function fixtureScope() {
  const acceptance = {objective:"edit", prove_by:["test"], done_when:"green", trace:["src"]};
  return {
    repo:"repo", host:"/desk", cwd:"/desk", head:writer.base, branch:"quest/q",
    desks:[{quest:"q", node:"(quest)", path:"/desk", ref:"quest/q", run_id:"quest-q",
      created_ts:1, detached:false, orphan:false, missing:false, dirty:false}],
    rollup:{quest:"q", ready:["n"], rollup:"active", nodes:[{node:"n", kind:"code", state:"todo", cycle:1}]},
    map:"m", inFlight:["q"], starts:[writer.base], ancestor:true,
    owners:[{slug:"q", owns:[writer.path]}], bookQuest:"q",
    nodes:[{id:"n", kind:"code", intent:"edit", output:"src/a.ts , src/b.ts", acceptance}],
    reviewed:"digest", current:"digest", clean:true, tracked:writer.path, regular:true,
    source:"x", required:{acceptance:[{node:"n", ...acceptance}], checks:[]}
  };
}

it("binds one reviewed tracked target to the current live desk and cycle", () => {
  const f = fixtureScope();
  const bound = bindWriter(writer, f, "id");
  assert.equal(bound.path, writer.path);
  for (const desk of [{node:"grade"}, {node:"draft"}, {orphan:true}, {dirty:true},
    {detached:true}, {missing:true}, {quest:"other"}]) {
    assert.throws(() => bindWriter(writer, {...f, desks:[{...f.desks[0], ...desk}]}, "id"));
  }
  for (const delta of [{desks:f.desks.concat(f.desks)}, {cwd:"/other"}, {clean:false},
    {head:"stale"}, {regular:false}, {tracked:""}, {current:"changed owns/book"},
    {starts:[]}, {ancestor:false}, {pin:"new",snapshot:"old"}, {inFlight:[]},
    {owners:[...f.owners,{slug:"z", owns:[writer.path]}]}, {bookQuest:"wrong"},
    ...[{ready:[]}, {rollup:"canceled"}, {quest:"wrong"}, {nodes:[]}].map(d => ({rollup:{...f.rollup,...d}}))]) {
    assert.throws(() => bindWriter(writer, {...f,...delta}, "id"), /writer_scope/);
  }
  for (const output of ["edit src/a.ts", "src/a.tsx", "src/A.ts", "src/a.ts,", "src/a.ts,src/a.ts",
    "src/a.ts,../x", "src/a.ts,*.ts", "src/a.ts,src//b", " src/a.ts"]) {
    assert.throws(() => bindWriter(writer, {...f,nodes:[{...f.nodes[0],output}]}, "id"));
  }
  revalidateWriter(bound, f);
  f.rollup.nodes[0].cycle++;
  assert.throws(() => revalidateWriter(bound, f), /writer_scope/);
});

it("verifies legacy array and structured prove_by parity in bindWriter", () => {
  const withProveBy = (
    bookProveBy: unknown,
    requiredProveBy: unknown,
  ) => {
    const f = fixtureScope();
    const bookAcc = { ...f.nodes[0].acceptance, prove_by: bookProveBy as never };
    const reqAcc = { ...f.required.acceptance[0], prove_by: requiredProveBy as never };
    return {
      ...f,
      nodes: [{ ...f.nodes[0], acceptance: bookAcc }],
      required: { ...f.required, acceptance: [reqAcc] },
    };
  };
  // Legacy array match
  assert.equal(bindWriter(writer, withProveBy(["make check-full"], ["make check-full"]), "id").path, writer.path);
  // Structured {cmds, checks} match with reordered keys
  assert.equal(
    bindWriter(
      writer,
      withProveBy({ checks: ["verify edge"], cmds: ["dune test"] }, { cmds: ["dune test"], checks: ["verify edge"] }),
      "id",
    ).path,
    writer.path,
  );
  // Gate-only structured (omitted cmds vs explicit empty cmds: [])
  assert.equal(
    bindWriter(
      writer,
      withProveBy({ checks: ["verify behavior"] }, { cmds: [], checks: ["verify behavior"] }),
      "id",
    ).path,
    writer.path,
  );
  // Cmds-only structured (omitted checks vs explicit empty checks: [])
  assert.equal(
    bindWriter(
      writer,
      withProveBy({ cmds: ["dune test"] }, { cmds: ["dune test"], checks: [] }),
      "id",
    ).path,
    writer.path,
  );
  // Mismatches and representation/shape violations reject with writer_scope
  for (const [bookPb, reqPb] of [
    [{ cmds: ["dune test"], checks: ["a"] }, { cmds: ["dune test"], checks: ["b"] }],
    [{ cmds: ["dune test"], checks: ["a"] }, { cmds: ["make check"], checks: ["a"] }],
    [["dune test"], { cmds: ["dune test"], checks: [] }],
    [{ cmds: ["dune test"] }, ["dune test"]],
    [{}, {}],
    [[], []],
    [{ cmds: ["dune test"], extra: ["x"] }, { cmds: ["dune test"], extra: ["x"] }],
  ]) {
    assert.throws(() => bindWriter(writer, withProveBy(bookPb, reqPb), "id"), /writer_scope/);
  }
});


import { replaceOnce } from "../subagent.ts";

it("does not misclassify unexpected parser exceptions as bad proposals", t => {
  const failure = new Error("parser fault");
  t.mock.method(JSON,"parse",()=>{throw failure;});
  assert.throws(()=>replaceOnce("x","id","{}"),err=>err===failure);
});

it("splices exactly one UTF-8 replacement as data, including literal dollar signs", () => {
  const proposal = {request_id:"id", old_text:"猫", new_text:"$&🍵"};
  const change = (source: string, extra = {}) =>
    replaceOnce(source, "id", JSON.stringify({...proposal, ...extra}));
  assert.equal(change("\ufeff猫\r\n"), "\ufeff$&🍵\r\n");
  assert.equal(change("猫!"), "$&🍵!");
  assert.equal(change("a猫", {new_text:""}), "a");
  for (const extra of [{path:"x"}, {commit:true}, {handoff:true}, {witness:"unused"}, {foo:0},
    {request_id:"old"}, {old_text:""}, {new_text:"猫"}, {new_text:null}, {new_text:"\0"},
    {new_text:"\ud800"}, {new_text:"猫".repeat(22000)}]) {
    assert.throws(() => change("猫", extra), /writer_failed/);
  }
  for (const s of ["猫猫", "absent", "猫\0", "猫\ud800"]) assert.throws(() => change(s));
  assert.throws(() => change("aaa", {old_text:"aa"}));
  for (const raw of ["null", "[]", "{}", "{", "git commit", JSON.stringify(proposal)+"!"]) {
    assert.throws(() => replaceOnce("猫", "id", raw), /writer_failed/);
  }
});

import { spawn } from "node:child_process";
import { once } from "node:events";
import { withWriterClaim } from "../subagent.ts";

it("serializes real and aliased claims across processes until a barrier opens", async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),"claim-"));
  t.after(() => fs.rmSync(root,{recursive:true,force:true}));
  const alias = root + "-link";
  fs.symlinkSync(root, alias);
  t.after(() => fs.unlinkSync(alias));
  const module = new URL("../subagent.ts", import.meta.url);
  const workers = [root, alias].map(dir => spawn(process.execPath, ["--input-type=module", "-e", `
    const { withWriterClaim } = await import(process.argv[2]);
    import { once } from "node:events";
    process.send("ready");
    await once(process, "message");
    try {
      await withWriterClaim(process.argv[1], async () => {
        process.send("entered");
        await once(process, "message");
      });
    } catch (err) { process.send(err.message); }
    process.disconnect();
  `,dir,module.href], {stdio:["ignore","ignore","inherit","ipc"]}));
  t.after(() => workers.forEach(w => w.kill()));
  const exits = workers.map(w => once(w,"close"));
  await Promise.all(workers.map(w => once(w,"message")));
  const outcomes = await Promise.all(workers.map(async w => {
    w.send("go");
    return (await once(w,"message"))[0];
  }));
  assert.deepEqual([...outcomes].sort(), ["entered","writer_busy"]);
  const other = fs.mkdtempSync(path.join(root,"other"));
  await withWriterClaim(other, async () => {});
  workers[outcomes.indexOf("entered")].send("release");
  for (const [code] of await Promise.all(exits)) assert.equal(code,0);
  await withWriterClaim(root, async () => {});
});

it("holds after cancellation and runtime error until close; parks unknown residue", async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(),"writer-"));
  t.after(() => fs.rmSync(dir,{recursive:true,force:true}));
  const enter = () => withWriterClaim(dir, async () => {});
  for (const kind of ["cancel","runtime"]) {
    const close = Promise.withResolvers<void>();
    const run = withWriterClaim(dir, async track => {
      track(close.promise);
      throw new Error(kind);
    });
    const rejected = assert.rejects(run, new RegExp(kind));
    await new Promise<void>(resolve => setImmediate(resolve));
    await assert.rejects(enter(), /writer_busy/);
    close.resolve();
    await rejected;
    await enter();
  }
  await assert.rejects(withWriterClaim(dir, async () => { throw new Error("no spawn"); }), /no spawn/);
  await enter();
  const file = path.join(dir,"not-a-directory");
  fs.writeFileSync(file,"");
  await assert.rejects(withWriterClaim(file, async () => {}), {code:"ENOTDIR"});
  await withWriterClaim(dir, async track => {
    const child = createPiSpawner(path.join(dir,"absent"))([],dir,"id");
    track(child.closed!);
    assert.notEqual((await child.promise).exit_code,0);
  });
  await enter();
  const lock = path.join(dir,"bp3-writer");
  await assert.rejects(withWriterClaim(dir, async () => {
    fs.renameSync(lock,lock+".old");
    fs.mkdirSync(lock);
  }), /writer_busy/);
  await assert.rejects(enter(), /writer_busy/);
});

import { authorPacket, launchWriter, writerEnv } from "../subagent.ts";

function fakePi(dir: string, body: string) {
  const file = path.join(dir,"pi");
  fs.writeFileSync(file,`#!${process.execPath}
const args = process.argv.slice(2);
if (args[0] === "--help") {
  console.log("--no-tools --no-mcp --no-extensions --no-skills --no-context-files --no-prompt-templates --no-approve --session-id --no-session");
  process.exit(0);
}
const p = JSON.parse(args.at(-1));
const change = {request_id:p.request_id, old_text:p.source, new_text:p.required.acceptance[0].objective};
const event = () => [JSON.stringify({type:"session",id:args[args.indexOf("--session-id")+1]}),
  JSON.stringify({type:"message_end",message:{role:"assistant",stopReason:"stop",
  content:[{type:"text",text:JSON.stringify(change)}]}}),
  JSON.stringify({type:"agent_settled",aborted:false})].join("\\n");
${body}`,{mode:0o700});
  return createPiSpawner(file);
}

it("delivers only a bounded packet to a real tool-less local process", async t => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),"packet-")));
  t.after(() => fs.rmSync(dir,{recursive:true,force:true}));
  const f = fixtureScope();
  const b = {...bindWriter(writer,f,"request"),desk:dir};
  const packet = (p:string) => authorPacket(b,f,p);
  const limit = 65536 - Buffer.byteLength(packet("a")) + 1;
  const full = "猫".repeat(Math.floor(limit/3)) + "a".repeat(limit%3);
  assert.equal(Buffer.byteLength(packet(full)),65536);
  assert.throws(() => packet(full+"x"),/invalid_args/);
  const env = writerEnv({PATH:process.env.PATH, SECRET:"parent", BP3_DECIDER:"human"});
  assert.deepEqual(env,{PATH:process.env.PATH,BP3_SUBAGENT_DEPTH:"1"});
  const run = (body:string, signal = new AbortController().signal) =>
    launchWriter(fakePi(dir,body),b,packet("--tools bash"),env,signal,() => {});
  const result = await run(`
    if (process.env.SECRET || process.env.BP3_DECIDER || process.cwd() !== ${JSON.stringify(dir)}) process.exit(2);
    require("node:fs").writeFileSync("args",JSON.stringify(args));
    console.log(event());`);
  assert.match(result.session_id,/^[0-9a-f-]{36}$/);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir,"args"),"utf8")),
    ["-p","--mode","json","--no-tools","--no-mcp","--no-extensions","--no-skills",
     "--no-context-files","--no-prompt-templates","--no-approve","--session-id",result.session_id,
     "--no-session",packet("--tools bash")]);
  assert.equal(replaceOnce(f.source,"request",result.final_text),"edit");
  for (const body of ["console.error(event())", "console.log(event().split('\\n').slice(0,2).join('\\n'))", "console.log(event()); process.stdout.write('{')",
    `console.log(event().split("\\n").slice(0,2).join("\\n"));
     console.log(JSON.stringify({type:"message_start",message:{role:"assistant"}}));
     console.log(JSON.stringify({type:"agent_settled",aborted:false}));`,
    ...["message_start","message_end"].map(type => `console.log(event().split("\\n").slice(0,2).join("\\n"));
     console.log(JSON.stringify({type:"${type}"}));
     console.log(JSON.stringify({type:"agent_settled",aborted:false}));`),
    "console.log(event()); process.exitCode=1", "console.log(event());console.log(JSON.stringify({type:'tool_execution_start'}))"]) {
    await assert.rejects(run(body),/writer_failed/);
  }
  const controller = new AbortController();
  const canceled = run("console.log(event())", controller.signal);
  controller.abort();
  await assert.rejects(canceled,/writer_failed/);
});

import { createHash, randomUUID } from "node:crypto";
import { proposeChange } from "../subagent.ts";

it("only inherits a frozen author checkpoint with independent one-use evidence", async t => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),"fork-")));
  t.after(() => fs.rmSync(dir,{recursive:true,force:true}));
  const f = fixtureScope();
  const b = {...bindWriter(writer,f,"request"),desk:dir};
  const {request_id, ...scope} = b;
  const digest = (s:string|Buffer) => createHash("sha256").update(s).digest("hex");
  const checkpoint = () => {
    const witness = randomUUID();
    const bytes = Buffer.from(JSON.stringify({witness}));
    return {role:"author" as const,scope,bytes,digest:digest(bytes),witnessHash:digest(witness)};
  };
  const used = new Set<string>();
  const run = (cp:ReturnType<typeof checkpoint>|undefined, body:string, fork=true, consumed=used) =>
    proposeChange(b,f,"edit",fakePi(dir,body),writerEnv({}),new AbortController().signal,
      () => {},fork,cp ? {snapshot:() => cp, consume(key:string) {
        if (consumed.has(key)) return false;
        consumed.add(key);
        return true;
      }} : undefined);
  const cp = checkpoint();
  const parent = path.join(dir,"live.jsonl");
  fs.writeFileSync(parent,cp.bytes);
  cp.bytes = fs.readFileSync(parent);
  fs.appendFileSync(parent,"later-marker");
  const proof = await run(cp,`
    const fs = require("node:fs");
    const file = args[args.indexOf("--fork")+1];
    const frozen = fs.readFileSync(file,"utf8");
    const {witness} = JSON.parse(frozen);
    if (args.join(" ").includes(witness) || frozen.includes("later-marker") || !fs.readFileSync("live.jsonl","utf8").endsWith("later-marker") ||
        args.includes("--no-session") || (fs.statSync(file).mode & 0o077)) process.exit(3);
    change.witness = witness;
    change.new_text = witness.slice(0,6);
    console.log(event());`);
  assert.equal(proof.next,JSON.parse(cp.bytes.toString()).witness.slice(0,6));
  assert.equal(proof.result.transfer,"inherited");
  assert.ok(!JSON.stringify(proof.result).includes(JSON.parse(cp.bytes.toString()).witness));
  await assert.rejects(run(cp,'require("node:fs").writeFileSync("spawned","");console.log(event())'),/writer_context/);
  const other = await run(cp,`change.witness = JSON.parse(require("node:fs").readFileSync(args[args.indexOf("--fork")+1])).witness;
    console.log(event());`,true,new Set());
  assert.equal(other.result.transfer,"inherited");
  for (const delta of [{role:"grader" as const},{scope:{...scope,node:"other"}},{digest:"bad"}]) {
    await assert.rejects(run({...checkpoint(),...delta} as typeof cp,
      'require("node:fs").writeFileSync("spawned","");console.log(event())'),/writer_context/);
  }
  assert.ok(!fs.existsSync(path.join(dir,"spawned")));
  await assert.rejects(run(checkpoint(),"console.log(event())"),/writer_context/);
  await assert.rejects(run(checkpoint(),"process.exit(1)"),/writer_context/);
  for (const input of [undefined,checkpoint()]) {
    const {result} = await run(input,`
      if (!args.includes("--no-session") || args.some(a=>["--continue","--conversation","--fork"].includes(a))) process.exit(1);
      console.log(event());`,!input);
    assert.equal(result.transfer,"packet");
    assert.equal(result.reason,input ? "fork_unsupported" : "no_verified_author_checkpoint");
  }
  const registry = new SubagentRegistry(() => assert.fail("no spawn"),{}, {});
  const task = {prompt:"edit",cwd:dir,writer:{...writer,checkpoint:cp}};
  for (const input of [task,{prompt:"edit",cwd:dir,checkpoint:cp}]) {
    const res = await registry.run([input]);
    assert.ok(!res.ok && res.error === "invalid_args");
  }
});

function registered(registry: SubagentRegistry) {
  type Execute = (id:string, params:unknown, signal?:AbortSignal, update?:unknown,
    ctx?:{cwd:string}) => Promise<{details:Record<string,unknown>}>;
  let execute!: Execute;
  bp3SubagentExtension({on() {}, registerTool(def:{execute:Execute}) {execute=def.execute;}} as never,registry);
  return async (params:unknown, cwd?:string, signal?:AbortSignal) =>
    (await execute("fixture",params,signal,undefined,cwd ? {cwd} : undefined)).details;
}

it("rejects caller checkpoints before even looking up a background handle", async () => {
  let kills=0, spawns=0;
  const execute = registered(new SubagentRegistry(() => {
    spawns++;
    return {kill:()=>{kills++;},promise:new Promise(()=>{})};
  },{},{}));
  const ordinary = {prompt:"edit",cwd:"/desk"};
  const {job_id} = await execute({action:"start",tasks:[ordinary]});
  for (const fields of [{checkpoint:{}},{writer:{...writer,checkpoint:{}}}]) {
    for (const action of ["cancel","wait","start","run"]) {
      const res = await execute({action,job_id,tasks:[{...ordinary,...fields}]});
      assert.equal(res.error,"invalid_args");
    }
  }
  assert.equal(spawns,1);
  assert.equal(kills,0);
  assert.equal((await execute({action:"cancel",job_id})).killed,1);
});

import { execFileSync } from "node:child_process";

it("applies one scoped edit through registered execute in a disposable map", async t => {
  const scratch = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),"writer-map-")));
  t.after(()=>fs.rmSync(scratch,{recursive:true,force:true}));
  const repo = path.join(scratch,"repo");
  const bin = path.join(scratch,"bin");
  for (const folder of [bin,repo+"/docs/maps/demo",repo+"/docs/quests/queue",repo+"/src",repo+"/plans"])
    fs.mkdirSync(folder,{recursive:true});
  fs.symlinkSync(process.env.BP3_WRITER_TEST_BIN ?? path.resolve("_build/default/src/quest/main.exe"),bin+"/bp3");
  const env = {PATH:bin+":"+process.env.PATH,HOME:scratch,XDG_DATA_HOME:scratch+"/xdg",
    BP3_DESKS_DIR:scratch+"/desks"};
  const cmd = (cwd:string, tool:string,...args:string[]) =>
    execFileSync(tool,args,{env,cwd,encoding:"utf8"}).trim();
  const bp = (...args:string[]) => JSON.parse(cmd(repo,"bp3",...args));
  const put = (name:string,value:unknown) => fs.writeFileSync(repo+"/"+name,JSON.stringify(value));
  fs.copyFileSync("plans/default.yaml",repo+"/plans/default.yaml");
  // Adjacent staging must also work near the filesystem component limit.
  const target = "src/"+"a".repeat(215)+".ts";
  const gate = "grep -qx edit "+target;
  put("backpack.json",{version:1,repo:"fixture",lifecycle:"alpha",execution:{gate}});
  const ctx = JSON.parse(fs.readFileSync("context.json","utf8"));
  ctx.repo="fixture";
  ctx.chapters.grading.gate.command=gate;
  put("context.json",ctx);
  const shared = ["src/shared/a.ts","src/common.ts"];
  fs.mkdirSync(repo+"/src/shared");
  for (const name of shared) fs.writeFileSync(repo+"/"+name,"x");
  put("docs/maps/demo/map.json",{version:1,id:"demo",status:"proposed",title:"Demo",tldr:"Demo",
    overlap_files:["./","src/comm?n.*"],
    context:"Scratch",tracks:[{id:"core",title:"Core"}],quests:[{slug:"queue",track:"core",
      label:"1.1",summary:"Edit",depends_on:[],owns:[target,...shared]},
      {slug:"other",track:"core",label:"1.2",summary:"Later",depends_on:["queue"],owns:["src/shared/**"]},
      {slug:"none-yet",track:"core",label:"1.3",summary:"Later",depends_on:["other"],owns:null}]});
  put("docs/quests/queue/quest.json",{version:1,quest:"queue",date:"2026-12-19",title:"Edit",tldr:"Edit",
    bump:"patch",status:"proposed",chapters:{nodes:[{id:"node-edit-1",kind:"code",title:"Edit",intent:"Edit",
      output:[target,...shared].join(", "),acceptance:{objective:"edit",prove_by:[gate],done_when:"green",trace:["src"]}}]}});
  fs.writeFileSync(repo+"/"+target,"x");
  const init = (...args:string[]) => cmd(repo,"git",...args);
  init("init","-q","-b","master");
  init("config","user.email","test@example.invalid");
  init("config","user.name","Fixture");
  init("add","."); init("commit","-qm","fixture");
  bp("repo","add");
  const map = bp("harness","desk","prepare","--map","demo").path;
  const cwd = fs.realpathSync(bp("harness","desk","prepare","--quest","queue","--base","map/demo").path);
  bp("q","c","--file","docs/quests/queue/quest.json");
  const git = (...args:string[]) => cmd(cwd,"git",...args);
  const base = git("rev-parse","HEAD");
  const file = cwd+"/"+target;
  const task = {writer:{...writer,path:target,base,quest:"queue",node:"node-edit-1"},cwd,mode:"leaf",prompt:"replace"};
  const request = {action:"run",tasks:[task]};
  const state = () => bp("q","queue","n","node-edit-1","r");
  const before = state();
  let spawns=0, barrier=()=>{}, compete=()=>{};
  const child = fakePi(bin,"console.log(event())");
  const registry = new SubagentRegistry((...args)=>{spawns++;return child(...args);},{},env,
    {beforeValidation:()=>barrier(),beforeRename:()=>compete()});
  const execute = registered(registry);
  const run = () => execute(request,cwd);
  const ordinary = {cwd,prompt:"ordinary"};
  for (const bad of [{tasks:[ordinary,task]},{tasks:[task,ordinary]},{tasks:[{...task,writer:null}]},{tasks:[task,task]},{action:"start"},
      ...[{tools:"all"},{checkpoint:{}},{mode:"coordinator"},{session_id:"reuse"},{brief_path:"missing"}]
        .map(extra=>({tasks:[{...task,...extra}]}))]) {
    assert.equal((await execute({...request,...bad},cwd)).error,"invalid_args");
  }
  for (const target of shared) {
    const res = await execute({action:"run",tasks:[{...task,writer:{...task.writer,path:target}}]},cwd);
    assert.equal(res.error,"writer_scope");
  }
  for (const PATH of [undefined,"",cwd]) {
    const unsafe = registered(new SubagentRegistry(child,{}, {...env,PATH}));
    assert.equal((await unsafe(request,cwd)).error,"invalid_args");
  }
  const bug = registered(new SubagentRegistry(child,{},env,{capability:()=>assert.fail("fixture bug")}));
  await assert.rejects(bug(request,cwd),/fixture bug/);
  const book = "docs/quests/queue/quest.json";
  fs.appendFileSync(cwd+"/"+book,"\n");
  git("commit","-qam","book drift");
  const drift = git("rev-parse","HEAD");
  git("replace",base,drift);
  task.writer.base=drift;
  assert.equal((await run()).error,"writer_scope");
  git("replace","-d",base);
  git("reset","--keep",base);
  task.writer.base=base;
  assert.equal(spawns,0);
  let close!:()=>void;
  const closed = new Promise<void>(resolve=>{close=resolve;});
  let started!:()=>void;
  const ready = new Promise<void>(resolve=>{started=resolve;});
  let killed=false;
  const delayed = registered(new SubagentRegistry((...args)=>{
    const actual=child(...args);
    started();
    return {...actual,kill:()=>{killed=true;},closed:Promise.all([closed,actual.closed]).then(()=>{})};
  },{},env,{capability:()=>({fork:false})}));
  const abort = new AbortController();
  const pending = delayed(request,cwd,abort.signal);
  await Promise.race([ready,pending.then(r=>assert.fail(JSON.stringify(r)))]);
  abort.abort();
  assert.ok(killed);
  assert.equal((await run()).error,"writer_busy");
  close();
  assert.equal((await pending).error,"writer_failed");
  assert.equal(fs.readFileSync(file,"utf8"),"x");
  barrier=()=>fs.writeFileSync(file,"external");
  assert.equal((await run()).error,"writer_scope");
  assert.equal(fs.readFileSync(file,"utf8"),"external");
  fs.writeFileSync(file,"x");
  barrier=()=>git("commit","--allow-empty","-qm","drift");
  assert.equal((await run()).error,"writer_scope");
  assert.notEqual(git("rev-parse","HEAD"),base);
  git("reset","--soft",base);
  barrier=()=>{};
  let competing:ReturnType<typeof run>|undefined;
  compete=()=>{competing=run();};
  const response=await run();
  assert.equal(response.ok,true,JSON.stringify(response));
  assert.equal((await competing)?.error,"writer_busy");
  const [result]=response.results as Record<string,unknown>[];
  assert.equal(result.transfer,"packet");
  assert.equal(result.reason,"no_verified_author_checkpoint");
  assert.equal(result.after,createHash("sha256").update("edit").digest("hex"));
  assert.equal(fs.readFileSync(file,"utf8"),"edit");
  assert.equal(git("diff","--name-only"),target);
  assert.equal(git("diff","--cached","--name-only"),"");
  assert.equal(git("rev-parse","HEAD"),base);
  for (const root of [map,repo]) assert.equal(fs.readFileSync(root+"/"+target,"utf8"),"x");
  assert.deepEqual(state().revisions,before.revisions);
  assert.equal(state().state,before.state);
  cmd(cwd,"grep","-qx","edit",target);
  git("add",target); git("commit","-qm","fixture edit");
  const commit=git("rev-parse","HEAD");
  task.writer.base=commit;
  compete=()=>{};
  fakePi(bin,'change.new_text="second";console.log(event())');
  let handed=false;
  barrier=()=>{
    cmd(cwd,"bp3","q","queue","n","node-edit-1","e","handoff","--commit",commit,"--reason","fixture coordinator");
    handed=true;
  };
  assert.equal((await run()).error,"writer_scope");
  assert.ok(handed);
  assert.equal(state().revisions.length,1);
  assert.equal(fs.readFileSync(file,"utf8"),"edit");
});

describe("tiers.ts pure subagent helpers", () => {
  it("resolves flash and pro tier models from config", () => {
    const cfg = { flash: "gemini-2.5-flash", pro: "claude-opus-4-6" };
    assert.equal(resolveTierModel("flash", cfg), "gemini-2.5-flash");
    assert.equal(resolveTierModel("pro", cfg), "claude-opus-4-6");
    assert.equal(resolveTierModel("flash", {}), undefined);
    assert.equal(resolveTierModel(undefined, cfg), undefined);
  });

  it("computes MD5 brief_digest matching OCaml Brief.digest_of (trim_trailing_nl) and rejects tampering", () => {
    const body = "Grade node n1 verbatim.\n";
    const digest = computeBriefDigest("Grade node n1 verbatim.");
    assert.equal(digest.length, 32);
    assert.deepEqual(verifyBriefDigest(body, digest), { ok: true });
    const bad = verifyBriefDigest(body + "extra", digest);
    assert.equal(bad.ok, false);
  });

  it("builds isolated pi -p --mode json --no-extensions spawn args", () => {
    const args = buildPiSpawnArgs(
      { prompt: "run brief", cwd: "/tmp/desk", tier: "flash", tools: "read,bash" },
      "gemini-2.5-flash",
      "sess-123",
    );
    assert.deepEqual(args, [
      "-p",
      "--mode",
      "json",
      "--no-extensions",
      "--model",
      "gemini-2.5-flash",
      "--thinking",
      "low",
      "--tools",
      "read,bash",
      "--session-id",
      "sess-123",
      "run brief",
    ]);

    const proArgs = buildPiSpawnArgs(
      { prompt: "deep audit", cwd: "/tmp/desk", tier: "pro", thinking: "high", tools: "all" },
      undefined,
      "sess-456",
    );
    assert.deepEqual(proArgs, [
      "-p",
      "--mode",
      "json",
      "--no-extensions",
      "--thinking",
      "high",
      "--session-id",
      "sess-456",
      "deep audit",
    ]);
  });

  it("parses Pi JSON event lines into finalText and token sums while skipping non-JSON", () => {
    const stdout = [
      "not json noise",
      JSON.stringify({
        type: "message_start",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "first draft" }],
          usage: { input: 100, output: 20 },
        },
      }),
      JSON.stringify({
        type: "message_end",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "first draft" }],
          usage: { input: 100, output: 20 },
        },
      }),
      JSON.stringify({
        type: "message_end",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "VERDICT: ship" }],
          usage: { input: 50, output: 10 },
        },
      }),
    ].join("\n");
    assert.deepEqual(parsePiJsonLines(stdout), {
      finalText: "VERDICT: ship",
      tokensIn: 150,
      tokensOut: 30,
    });
  });

  it("omits --no-extensions iff mode is coordinator while preserving --session-id", () => {
    const leafArgs = buildPiSpawnArgs(
      { prompt: "grade", cwd: "/tmp/desk", mode: "leaf", tier: "flash" },
      "gemini-2.5-flash",
      "sess-leaf",
    );
    assert.equal(leafArgs.includes("--no-extensions"), true);
    assert.deepEqual(leafArgs.slice(-3), ["--session-id", "sess-leaf", "grade"]);

    const coordArgs = buildPiSpawnArgs(
      { prompt: "/induct q1", cwd: "/tmp/repo", mode: "coordinator" },
      undefined,
      "sess-coord",
    );
    assert.equal(coordArgs.includes("--no-extensions"), false);
    assert.deepEqual(coordArgs, ["-p", "--mode", "json", "--session-id", "sess-coord", "/induct q1"]);
  });

  it("parses BP3_SUBAGENT_DEPTH fail-closed on negative, float, non-numeric, or unsafe values", () => {
    assert.deepEqual(parseSubagentDepth({}), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "" }), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "   " }), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "0" }), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "1" }), { ok: true, depth: 1 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: " 2 " }), { ok: true, depth: 2 });

    for (const bad of ["-1", "1.5", "abc", "+1", "1e2", "9999999999999999999999"]) {
      const res = parseSubagentDepth({ BP3_SUBAGENT_DEPTH: bad });
      assert.equal(res.ok, false, `expected ${bad} to fail`);
    }
  });

  it("buildChildEnv strips parent session/repo/decider vars, preserves BP3_DB/BP3_DESKS_DIR/BP3_GLOBAL_HOME, and sets depth", () => {
    const parent: NodeJS.ProcessEnv = {
      PATH: "/usr/bin:/bin",
      HOME: "/Users/test",
      BP3_DB: "/tmp/custom.sqlite",
      BP3_DESKS_DIR: "/tmp/custom-desks",
      BP3_GLOBAL_HOME: "/tmp/custom-home",
      BP3_ROOT: "/Users/test/m/bp3",
      BP3_DECIDER: "human",
      PI_SESSION_ID: "parent-sid",
      PI_SESSION_FILE: "/tmp/parent.jsonl",
      PI_PROVIDER: "google-ai-ultra",
      PI_MODEL: "gemini-4-neon",
      PI_REASONING_LEVEL: "medium",
      BP3_SUBAGENT_DEPTH: "0",
    };
    const child = buildChildEnv(parent, 1);
    for (const key of STRIPPED_CHILD_ENV_KEYS) {
      assert.equal(child[key], undefined, `expected ${key} to be stripped`);
      assert.notEqual(parent[key], undefined, `expected parentEnv not to be mutated (${key})`);
    }
    assert.equal(child.BP3_DB, "/tmp/custom.sqlite");
    assert.equal(child.BP3_DESKS_DIR, "/tmp/custom-desks");
    assert.equal(child.BP3_GLOBAL_HOME, "/tmp/custom-home");
    assert.equal(child.PATH, "/usr/bin:/bin");
    assert.equal(child.HOME, "/Users/test");
    assert.equal(child.BP3_SUBAGENT_DEPTH, "1");
  });

  it("createPiJsonLineParser matches parsePiJsonLines across arbitrary chunk splits and CRLF", () => {
    const lines = [
      "noise before json",
      JSON.stringify({
        type: "message_end",
        message: { role: "assistant", content: "step 1", usage: { input: 42, output: 8 } },
      }),
      JSON.stringify({
        type: "message_end",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "final 🚀 ok" }],
          usage: { input: 100, output: 25 },
        },
      }),
    ];
    const full = lines.join("\r\n"); // trailing line has no newline
    const expected = parsePiJsonLines(full);
    assert.deepEqual(expected, { finalText: "final 🚀 ok", tokensIn: 142, tokensOut: 33 });

    for (const step of [1, 3, 7, 19, 64]) {
      const parser = createPiJsonLineParser();
      for (let i = 0; i < full.length; i += step) {
        parser.push(full.slice(i, i + step));
      }
      assert.deepEqual(parser.finish(), expected, `mismatch at chunk step=${step}`);
    }
  });
});

import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import bp3SubagentExtension, {
  appendTail,
  createPiSpawner,
  SubagentRegistry,
  type SpawnHandle,
  type SubagentResult,
  type SubagentSpawner,
} from "../subagent.ts";

describe("subagent.ts SubagentRegistry & Pi extension", () => {
  it("enforces bounded concurrency on sync run and preserves order", async () => {
    let active = 0;
    let peak = 0;
    const spawner: SubagentSpawner = (_args, _cwd, sid) => ({
      kill: () => {},
      promise: new Promise<SubagentResult>((resolve) => {
        active++;
        if (active > peak) peak = active;
        setTimeout(() => {
          active--;
          resolve({ session_id: sid, exit_code: 0, final_text: "ok-" + sid, missing_verdict: false, tokens_in: 10, tokens_out: 5, wall_s: 0.01 });
        }, 15);
      }),
    });
    const reg = new SubagentRegistry(spawner, {});
    const tasks = ["s1", "s2", "s3", "s4", "s5"].map((sid) => ({ prompt: "hi", cwd: "/tmp", session_id: sid }));
    const res = await reg.run(tasks, 2);
    assert.equal(res.ok, true);
    assert.equal(peak, 2);
    if (res.ok && "results" in res) {
      assert.deepEqual(res.results.map((r) => r.session_id), ["s1", "s2", "s3", "s4", "s5"]);
    }
  });

  it("rejects mismatched brief_digest pre-spawn without spawning any child", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "bp3-sub-"));
    try {
      const briefPath = path.join(tmp, "brief.md");
      fs.writeFileSync(briefPath, "verbatim brief", "utf8");
      let spawned = 0;
      const spawner: SubagentSpawner = (_args, _cwd, sid) => {
        spawned++;
        return {
          kill: () => {},
          promise: Promise.resolve({ session_id: sid, exit_code: 0, final_text: "ok", missing_verdict: false, tokens_in: 1, tokens_out: 1, wall_s: 0 }),
        };
      };
      const reg = new SubagentRegistry(spawner, {});
      const bad = await reg.run([{ prompt: "p", cwd: tmp, brief_path: briefPath, brief_digest: "00000000000000000000000000000000" }]);
      assert.equal(bad.ok, false);
      assert.equal(spawned, 0);

      const good = await reg.run([{ prompt: "p", cwd: tmp, brief_path: briefPath, brief_digest: computeBriefDigest("verbatim brief") }]);
      assert.equal(good.ok, true);
      assert.equal(spawned, 1);
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("supports background start/wait, cancel, and session_shutdown kill", async () => {
    let kills = 0;
    const resolvers: Array<() => void> = [];
    const spawner: SubagentSpawner = (_args, _cwd, sid): SpawnHandle => {
      let done!: (r: SubagentResult) => void;
      const promise = new Promise<SubagentResult>((resolve) => {
        done = resolve;
        resolvers.push(() => resolve({ session_id: sid, exit_code: 0, final_text: "done", missing_verdict: false, tokens_in: 1, tokens_out: 1, wall_s: 0 }));
      });
      return {
        kill: () => {
          kills++;
          done({ session_id: sid, exit_code: 130, final_text: "killed", missing_verdict: true, tokens_in: 0, tokens_out: 0, wall_s: 0 });
        },
        promise,
      };
    };
    const reg = new SubagentRegistry(spawner, {});
    const started = reg.start([{ prompt: "bg1", cwd: "/tmp", session_id: "bg-1" }]);
    assert.equal(started.ok, true);
    if (!started.ok || !("job_id" in started)) throw new Error("expected job_id");
    resolvers.shift()?.();
    const waited = await reg.wait(started.job_id);
    assert.equal(waited.ok, true);

    const started2 = reg.start([{ prompt: "bg2", cwd: "/tmp", session_id: "bg-2" }]);
    if (!started2.ok || !("job_id" in started2)) throw new Error("expected job_id");
    const canceled = reg.cancel(started2.job_id);
    assert.equal(canceled.ok, true);
    assert.equal(kills, 1);

    reg.start([{ prompt: "bg3", cwd: "/tmp", session_id: "bg-3" }]);
    const events: string[] = [];
    const toolsReg: string[] = [];
    let shutdownFn: (() => void) | undefined;
    const fakePi = {
      on: (name: string, fn: () => void) => { events.push(name); if (name === "session_shutdown") shutdownFn = fn; },
      registerTool: (def: { name: string }) => { toolsReg.push(def.name); },
    };
    bp3SubagentExtension(fakePi as unknown as Parameters<typeof bp3SubagentExtension>[0], reg);
    assert.deepEqual(events, ["session_shutdown"]);
    assert.deepEqual(toolsReg, ["bp3_subagent"]);
    shutdownFn?.();
    assert.equal(kills, 2);
  });

  it("stops queued tasks on cancel and kills active sync run() jobs on shutdownAll", async () => {
    let spawned = 0;
    const spawner: SubagentSpawner = (_args, _cwd, sid): SpawnHandle => {
      spawned++;
      let done!: (r: SubagentResult) => void;
      const promise = new Promise<SubagentResult>((resolve) => { done = resolve; });
      return {
        kill: () => done({ session_id: sid, exit_code: 130, final_text: "killed", missing_verdict: true, tokens_in: 0, tokens_out: 0, wall_s: 0 }),
        promise,
      };
    };
    const reg = new SubagentRegistry(spawner, {});
    const started = reg.start(
      [
        { prompt: "t1", cwd: "/tmp", session_id: "q1" },
        { prompt: "t2", cwd: "/tmp", session_id: "q2" },
        { prompt: "t3", cwd: "/tmp", session_id: "q3" },
      ],
      1,
    );
    if (!started.ok || !("job_id" in started)) throw new Error("expected job_id");
    assert.equal(spawned, 1);
    reg.cancel(started.job_id);
    await new Promise((r) => setTimeout(r, 10));
    assert.equal(spawned, 1);

    // Sync run() with queued tasks tracked by shutdownAll() returns dense exit-130 results
    const pendingSync = reg.run(
      [
        { prompt: "sync1", cwd: "/tmp", session_id: "sy1" },
        { prompt: "sync2", cwd: "/tmp", session_id: "sy2" },
        { prompt: "sync3", cwd: "/tmp", session_id: "sy3" },
      ],
      1,
    );
    const killedOnShutdown = reg.shutdownAll();
    assert.equal(killedOnShutdown, 1);
    const syncRes = await pendingSync;
    assert.equal(syncRes.ok, true);
    if (syncRes.ok && "results" in syncRes) {
      assert.deepEqual(syncRes.results.map((r) => r.session_id), ["sy1", "sy2", "sy3"]);
      assert.deepEqual(syncRes.results.map((r) => r.exit_code), [130, 130, 130]);
    }
  });

  it("enforces coordinator depth cap, env sanitization, and batch validation pre-spawn", async () => {
    const calls: Array<{ args: readonly string[]; cwd: string; sid: string; env?: NodeJS.ProcessEnv }> = [];
    const spawner: SubagentSpawner = (args, cwd, sid, env) => {
      calls.push({ args, cwd, sid, env });
      return {
        kill: () => {},
        promise: Promise.resolve({
          session_id: sid,
          exit_code: 0,
          final_text: "ok",
          missing_verdict: false,
          tokens_in: 1,
          tokens_out: 1,
          wall_s: 0,
        }),
      };
    };

    const rootEnv: NodeJS.ProcessEnv = {
      PATH: "/usr/bin:/bin",
      BP3_DB: "/tmp/test.sqlite",
      BP3_DESKS_DIR: "/tmp/test-desks",
      BP3_GLOBAL_HOME: "/tmp/test-home",
      BP3_ROOT: "/Users/test/m/bp3",
      BP3_DECIDER: "human",
      PI_SESSION_ID: "parent-session",
      PI_SESSION_FILE: "/tmp/parent.jsonl",
      PI_PROVIDER: "google-ai-ultra",
      PI_MODEL: "gemini-4-neon",
      PI_REASONING_LEVEL: "medium",
    };

    // Depth 0: coordinator allowed, omits --no-extensions, sanitizes env, sets depth=1
    const reg0 = new SubagentRegistry(spawner, {}, rootEnv);
    const okCoord = await reg0.run([
      { mode: "coordinator", cwd: "/tmp/repo-a", prompt: "/induct q1", session_id: "coord-1" },
    ]);
    assert.equal(okCoord.ok, true);
    assert.equal(calls.length, 1);
    assert.equal(calls[0].args.includes("--no-extensions"), false);
    assert.equal(calls[0].env?.BP3_SUBAGENT_DEPTH, "1");
    assert.equal(calls[0].env?.BP3_DB, "/tmp/test.sqlite");
    assert.equal(calls[0].env?.BP3_DESKS_DIR, "/tmp/test-desks");
    assert.equal(calls[0].env?.BP3_GLOBAL_HOME, "/tmp/test-home");
    for (const key of STRIPPED_CHILD_ENV_KEYS) {
      assert.equal(calls[0].env?.[key], undefined, `expected ${key} stripped`);
    }

    // Depth 1: coordinator refused pre-spawn (run & start), leaf allowed with depth=2
    const reg1 = new SubagentRegistry(spawner, {}, { ...rootEnv, BP3_SUBAGENT_DEPTH: "1" });
    const refusedRun = await reg1.run([{ mode: "coordinator", cwd: "/tmp", prompt: "nested" }]);
    assert.equal(refusedRun.ok, false);
    if (!refusedRun.ok) assert.equal(refusedRun.error, "depth_cap_exceeded");
    const refusedStart = reg1.start([{ mode: "coordinator", cwd: "/tmp", prompt: "nested" }]);
    assert.equal(refusedStart.ok, false);
    if (!refusedStart.ok) assert.equal(refusedStart.error, "depth_cap_exceeded");
    assert.equal(calls.length, 1);

    const okLeafAt1 = await reg1.run([{ mode: "leaf", cwd: "/tmp", prompt: "grade", session_id: "leaf-2" }]);
    assert.equal(okLeafAt1.ok, true);
    assert.equal(calls.length, 2);
    assert.equal(calls[1].args.includes("--no-extensions"), true);
    assert.equal(calls[1].env?.BP3_SUBAGENT_DEPTH, "2");

    // Malformed depth: coordinator fails closed, leaf succeeds clamped to depth=1
    for (const badDepth of ["bogus", "-1", "1.5"]) {
      const regBad = new SubagentRegistry(spawner, {}, { ...rootEnv, BP3_SUBAGENT_DEPTH: badDepth });
      const badCoord = await regBad.run([{ mode: "coordinator", cwd: "/tmp", prompt: "nope" }]);
      assert.equal(badCoord.ok, false);
      if (!badCoord.ok) assert.equal(badCoord.error, "depth_cap_exceeded");
    }
    const countBeforeLeaf = calls.length;
    const regBadLeaf = new SubagentRegistry(spawner, {}, { ...rootEnv, BP3_SUBAGENT_DEPTH: "bogus" });
    const leafBad = await regBadLeaf.run([{ cwd: "/tmp", prompt: "grade" }]);
    assert.equal(leafBad.ok, true);
    assert.equal(calls.length, countBeforeLeaf + 1);
    assert.equal(calls[countBeforeLeaf].env?.BP3_SUBAGENT_DEPTH, "1");

    // Invalid mode, blank prompt/cwd, and duplicate session_id rejected pre-spawn
    const countBeforeBad = calls.length;
    const invalidMode = await reg0.run([
      { mode: "swarm" as unknown as "leaf", cwd: "/tmp", prompt: "hi" },
    ]);
    assert.equal(invalidMode.ok, false);
    if (!invalidMode.ok) assert.equal(invalidMode.error, "invalid_args");

    const blankPrompt = await reg0.run([{ cwd: "/tmp", prompt: "   " }]);
    assert.equal(blankPrompt.ok, false);
    if (!blankPrompt.ok) assert.equal(blankPrompt.error, "invalid_args");

    const blankCwd = await reg0.run([{ cwd: " ", prompt: "hi" }]);
    assert.equal(blankCwd.ok, false);
    if (!blankCwd.ok) assert.equal(blankCwd.error, "invalid_args");

    const dupSid = await reg0.run([
      { cwd: "/tmp", prompt: "a", session_id: "dup-1" },
      { cwd: "/tmp", prompt: "b", session_id: "dup-1" },
    ]);
    assert.equal(dupSid.ok, false);
    if (!dupSid.ok) assert.equal(dupSid.error, "invalid_args");
    assert.equal(calls.length, countBeforeBad);

    // Tool schema exposes documented mode property
    let registeredSchema: Record<string, unknown> | undefined;
    const fakePi = {
      on: () => {},
      registerTool: (def: { parameters: Record<string, unknown> }) => {
        registeredSchema = def.parameters;
      },
    };
    bp3SubagentExtension(fakePi as unknown as Parameters<typeof bp3SubagentExtension>[0], reg0);
    const props = (
      (
        (registeredSchema?.properties as Record<string, unknown>)?.tasks as Record<string, unknown>
      )?.items as Record<string, unknown>
    )?.properties as Record<string, Record<string, unknown>>;
    assert.deepEqual(props.mode.enum, ["leaf", "coordinator"]);
    assert.equal(typeof props.mode.description, "string");
    assert.ok((props.mode.description as string).length > 10);
  });

  it("streams split multi-byte UTF-8 JSONL chunks cleanly and caps trailing stderr at 32 KB", async () => {
    assert.equal(appendTail("abc", "def", 4), "cdef");
    assert.equal(appendTail("abc", "def", 0), "");

    const nodeSpawner = createPiSpawner(process.execPath, 100);
    // Split a 4-byte UTF-8 emoji (🚀 = F0 9F 9A 80) across two raw Buffer writes
    const utf8Script = `
      const line = JSON.stringify({
        type: "message_end",
        message: { role: "assistant", content: [{ type: "text", text: "shipped 🚀 日本語" }], usage: { input: 12, output: 7 } }
      }) + "\\n";
      const buf = Buffer.from(line, "utf8");
      const rocket = Buffer.from([0xf0, 0x9f, 0x9a, 0x80]);
      const rocketIdx = buf.indexOf(rocket);
      process.stdout.write(buf.subarray(0, rocketIdx + 2));
      setTimeout(() => {
        process.stdout.write(buf.subarray(rocketIdx + 2));
      }, 15);
    `;
    const utf8Handle = nodeSpawner(["-e", utf8Script], os.tmpdir(), "utf8-1", process.env);
    const utf8Res = await utf8Handle.promise;
    assert.equal(utf8Res.exit_code, 0);
    assert.equal(utf8Res.final_text, "shipped 🚀 日本語");
    assert.equal(utf8Res.missing_verdict, false);
    assert.equal(utf8Res.stderr, undefined);
    assert.equal(utf8Res.final_text.includes("\uFFFD"), false);
    assert.equal(utf8Res.tokens_in, 12);
    assert.equal(utf8Res.tokens_out, 7);
    // Calling kill() after exit is a safe no-op
    utf8Handle.kill();

    const stderrScript = `
      process.stderr.write("A".repeat(40000));
      process.stderr.write("TAIL_MARKER");
      process.exit(2);
    `;
    const errHandle = nodeSpawner(["-e", stderrScript], os.tmpdir(), "stderr-1", process.env);
    const errRes = await errHandle.promise;
    assert.equal(errRes.exit_code, 2);
    assert.equal(errRes.final_text, "");
    assert.equal(errRes.missing_verdict, true);
    assert.equal(errRes.stderr?.endsWith("TAIL_MARKER"), true);
    assert.equal(errRes.stderr?.length, 32 * 1024);

    // Ticket #114: exit 0 with stderr warning and empty stdout must NOT conflate stderr into final_text
    const emptyExit0Script = `
      process.stderr.write("Warning: session warning only\\n");
      process.exit(0);
    `;
    const emptyHandle = nodeSpawner(["-e", emptyExit0Script], os.tmpdir(), "empty-0", process.env);
    const emptyRes = await emptyHandle.promise;
    assert.equal(emptyRes.exit_code, 0);
    assert.equal(emptyRes.final_text, "");
    assert.equal(emptyRes.missing_verdict, true);
    assert.equal(emptyRes.stderr, "Warning: session warning only");
  });

  it("kills child and spawned grandchild via POSIX process group on cancel", async () => {
    if (process.platform === "win32") return;
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "bp3-pgroup-"));
    try {
      const pidFile = path.join(tmp, "grandchild.pid");
      const parentScript = `
        const { spawn } = require("node:child_process");
        const fs = require("node:fs");
        const grand = spawn(process.execPath, ["-e", "setInterval(() => {}, 10000)"], { stdio: "ignore" });
        fs.writeFileSync(${JSON.stringify(pidFile)}, String(grand.pid), "utf8");
        setInterval(() => {}, 10000);
      `;
      const nodeSpawner = createPiSpawner(process.execPath, 100);
      const handle = nodeSpawner(["-e", parentScript], tmp, "pgroup-1", process.env);

      let grandPid = 0;
      for (let i = 0; i < 60; i++) {
        if (fs.existsSync(pidFile)) {
          const raw = fs.readFileSync(pidFile, "utf8").trim();
          if (/^[0-9]+$/.test(raw)) {
            grandPid = Number(raw);
            break;
          }
        }
        await new Promise((r) => setTimeout(r, 25));
      }
      assert.ok(grandPid > 0, "expected grandchild pid to be recorded");
      // Confirm grandchild is alive before cancel
      process.kill(grandPid, 0);

      handle.kill();
      await handle.promise;

      // Confirm grandchild was reaped by process-group signal
      let alive = true;
      for (let i = 0; i < 40; i++) {
        try {
          process.kill(grandPid, 0);
          await new Promise((r) => setTimeout(r, 25));
        } catch (err) {
          if ((err as NodeJS.ErrnoException).code === "ESRCH") {
            alive = false;
            break;
          }
          throw err;
        }
      }
      assert.equal(alive, false, `grandchild PID ${grandPid} survived process-group cancel`);
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});
