(* suites — the pure core of run-suites (test-pyramid tier.1): the
   suite table, selection, launch order, budget decisions and the
   lines the runner prints. No process, clock or file here; the
   executable (run_suites.ml) does the I/O around it. *)

type row = {
  name : string; tier : string; cmd : string; budget_s : int;
  serial : bool; why : string; paths : string;
}

(* A table or usage error; the runner prints it and exits 2. *)
exception Table_error of string

let fail fmt = Printf.ksprintf (fun s -> raise (Table_error s)) fmt

let all_digits s = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s

let positive_int s =
  match int_of_string_opt s with
  | Some n when all_digits s && n > 0 -> Some n
  | _ -> None

let resolve_jobs ~flag ~env ~default =
  let parse source raw =
    match positive_int raw with
    | Some n -> Ok n
    | None -> Error (source ^ " must be a positive integer") in
  match flag, env with
  | Some v, _ -> parse "--jobs" v
  | None, Some v -> parse "BP3_SUITE_JOBS" v
  | None, None -> Ok (max 1 default)

(* The tiers, fastest first: unit runs in `make check`, fixture and slow
   join it in `make check-full` (test-pyramid tier.2). *)
let tiers = [ "unit"; "fixture"; "slow" ]

(* One row: exactly 7 tab-separated fields, '-' for an empty one. *)
let parse_row ~where line =
  let fields = String.split_on_char '\t' line in
  let n = List.length fields in
  if n <> 7 then fail "%s: expected 7 tab-separated fields, got %d" where n;
  if List.mem "" fields then fail "%s: empty field (use '-')" where;
  match fields with
  | [ name; tier; cmd; budget; serial; why; paths ] ->
      (* the name becomes a directory under the run's temp dir, removed
         when the suite passes: no '/', no leading dot, no '..' *)
      let name_ok = name.[0] <> '.' && String.for_all (fun c ->
          (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
          || c = '-' || c = '_' || c = '.') name in
      if not name_ok then fail "%s: suite name must be letters, digits, '-', '_' or '.', not starting with '.': %s" where name;
      if not (List.mem tier tiers) then fail "%s: tier must be unit, fixture or slow: %s" where tier;
      let budget_s = match positive_int budget with
        | Some b -> b
        | None -> fail "%s: budget_s must be a positive integer: %s" where budget in
      let serial = match serial with
        | "0" -> false | "1" -> true
        | s -> fail "%s: serial must be 0 or 1: %s" where s in
      if tier = "slow" && why = "-" then fail "%s: slow row %s needs a why" where name;
      { name; tier; cmd; budget_s; serial; why; paths }
  | _ -> assert false

(* The whole table: '#' lines and blank lines skipped, names unique. *)
let parse_table ~file text =
  let rows = ref [] in
  List.iteri (fun i line ->
      if line <> "" && line.[0] <> '#' then begin
        let r = parse_row ~where:(Printf.sprintf "%s:%d" file (i + 1)) line in
        if List.exists (fun x -> x.name = r.name) !rows then
          fail "%s:%d: duplicate suite name: %s" file (i + 1) r.name;
        rows := r :: !rows
      end)
    (String.split_on_char '\n' text);
  if !rows = [] then fail "empty suite table: %s" file;
  List.rev !rows

let valid_tier t = List.mem t tiers

(* Rows in table order whose tier is listed and, when [only] is given,
   whose name is in it; an unknown [only] name is an error. *)
let select ~tiers ~only rows =
  (match only with
   | Some names ->
       List.iter (fun n -> if not (List.exists (fun r -> r.name = n) rows) then fail "unknown suite: %s" n) names
   | None -> ());
  List.filter (fun r ->
      List.mem r.tier tiers
      && (match only with Some names -> List.mem r.name names | None -> true)) rows

(* Largest budget first (budgets track run time), ties in table order,
   so the longest suite never starts behind short ones. *)
let launch_order rows = List.stable_sort (fun a b -> compare b.budget_s a.budget_s) rows

(* Only a real overrun fails: strictly more than the budget. *)
let over_budget ~now_ms ~start_ms ~budget_s = now_ms - start_ms > budget_s * 1000

(* Host CPU load sample paired with logical CPU count (clamped >= 1). *)
type load_sample = { load1 : float option; cpus : int }

let max_budget_scale = 10

let is_nonneg_decimal_float s =
  match String.split_on_char '.' s with
  | [ whole ] -> all_digits whole
  | [ whole; frac ] -> all_digits whole && all_digits frac
  | _ -> false

let parse_loadavg raw =
  let tokens =
    raw
    |> String.map (function '\t' | '\n' | '\r' -> ' ' | c -> c)
    |> String.split_on_char ' '
    |> List.filter ((<>) "") in
  let first_num =
    match tokens with
    | "{" :: v :: rest when List.mem "}" rest -> Some v
    | v :: _ -> Some v
    | [] -> None in
  match first_num with
  | Some s when is_nonneg_decimal_float s ->
      (match float_of_string_opt s with
       | Some v when Float.is_finite v && v >= 0.0 -> Some v
       | _ -> None)
  | _ -> None

let max_load prev next =
  match prev, next with
  | Some p, Some n -> Some (Float.max p n)
  | Some p, None -> Some p
  | None, Some n -> Some n
  | None, None -> None

let effective_budget_s ~budget_s sample =
  let cpus = max 1 sample.cpus in
  match sample.load1 with
  | Some l when Float.is_finite l && l > float_of_int cpus ->
      let ratio = Float.ceil (l /. float_of_int cpus) in
      let scale =
        if ratio >= float_of_int max_budget_scale then max_budget_scale
        else max 1 (int_of_float ratio) in
      budget_s * scale
  | _ -> budget_s

(* Milliseconds as seconds with one decimal, truncated: 1234 -> "1.2". *)
let secs ms = Printf.sprintf "%d.%d" (ms / 1000) (ms mod 1000 / 100)

let format_tuple ~took_ms sample =
  let cpus = max 1 sample.cpus in
  let load_s =
    match sample.load1 with
    | Some l when Float.is_finite l && l >= 0.0 -> Printf.sprintf "%.1f" l
    | _ -> "-" in
  Printf.sprintf "(%ss, load %s/%dc)" (secs took_ms) load_s cpus

type outcome = Passed | Exit of int | Budget

let result_line ?(strict_budget = false) r ~took_ms ~load outcome =
  let eff = if strict_budget then r.budget_s else effective_budget_s ~budget_s:r.budget_s load in
  let budget_s =
    if eff > r.budget_s then Printf.sprintf "(budget %ds -> %ds)" r.budget_s eff
    else Printf.sprintf "(budget %ds)" r.budget_s in
  let word, note = match outcome with
    | Passed -> "ok", ""
    | Exit rc -> "FAIL", Printf.sprintf "  rc=%d" rc
    | Budget -> "FAIL", "  budget exceeded, group killed" in
  Printf.sprintf "  %-4s %-22s %s  %s%s" word r.name (format_tuple ~took_ms load) budget_s note

(* The --report table: share of base budget used, highest first, ties by name. *)
let report_lines results =
  let rows = List.map (fun (r, took_ms, load) ->
      (took_ms / 10 / r.budget_s, r.name, format_tuple ~took_ms load, r.budget_s)) results in
  let sorted = List.sort (fun (p1, n1, _, _) (p2, n2, _, _) -> if p1 <> p2 then compare p2 p1 else compare n1 n2) rows in
  "run-suites: report (actual vs budget, highest share first)"
  :: List.map (fun (pct, n, tup, b) -> Printf.sprintf "  %3d%%  %-22s %s  budget %ds" pct n tup b) sorted

let summary_ok ~count ~wall_ms ~sum_ms ~load =
  Printf.sprintf "run-suites: ok %d/%d  wall %s  (serial sum %ss)" count count (format_tuple ~took_ms:wall_ms load) (secs sum_ms)

let summary_fail ~failed ~count ~wall_ms ~load =
  Printf.sprintf "run-suites: FAIL %d/%d:%s  wall %s" (List.length failed) count
    (String.concat "" (List.map (fun n -> " " ^ n) failed)) (format_tuple ~took_ms:wall_ms load)

(* The exit code for a signal that stopped the run: 128 + its number. *)
let signal_exit s =
  if s = Sys.sigint then 130 else if s = Sys.sigterm then 143
  else if s = Sys.sighup then 129 else if s = Sys.sigquit then 131 else 1

(* A suite's environment: only the allowlisted variables and every
   LC_*, then its own HOME, TMPDIR and name. Nothing else reaches it. *)
let allowlist = [ "PATH"; "LANG"; "SDKROOT"; "OPAM_SWITCH_PREFIX"; "CAML_LD_LIBRARY_PATH";
                  "OCAMLPATH"; "OCAML_TOPLEVEL_PATH"; "NODE_PATH"; "NODE_OPTIONS" ]

let suite_env ~caller ~home ~name =
  let keep kv = match String.index_opt kv '=' with
    | Some i -> let k = String.sub kv 0 i in
        List.mem k allowlist || (String.length k > 3 && String.sub k 0 3 = "LC_")
    | None -> false in
  List.filter keep caller
  @ [ "HOME=" ^ home; "TMPDIR=" ^ home ^ "/t"; "BP3_DB=" ^ home ^ "/bp3.sqlite";
      "BP3_SUITE=" ^ name; "GIT_CONFIG_NOSYSTEM=1" ]
