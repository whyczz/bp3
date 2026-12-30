(* util — small pure + stdlib/unix/yojson primitives shared across src/quest/.
   Zero domain knowledge: no quest, node, or ledger concepts live here. *)

(* ---------- string ---------- *)
let contains_sub s sub =
  let n = String.length s and m = String.length sub in
  if m = 0 then true
  else if m > n then false
  else
    let rec at i j = j = m || (s.[i + j] = sub.[j] && at i (j + 1)) in
    let rec loop i = i + m <= n && (at i 0 || loop (i + 1)) in
    loop 0

let strip_prefix ~prefix s =
  let plen = String.length prefix and slen = String.length s in
  if slen >= plen && String.sub s 0 plen = prefix then
    Some (String.sub s plen (slen - plen))
  else None

let duplicate_strings xs =
  let rec go prev acc = function
    | [] -> List.rev acc
    | x :: rest ->
        let acc = if prev = Some x && not (List.mem x acc) then x :: acc else acc in
        go (Some x) acc rest in
  go None [] (List.sort String.compare xs)

(* ---------- filesystem ---------- *)
let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/" || Sys.file_exists dir then ()
  else begin
    mkdir_p (Filename.dirname dir);
    try Unix.mkdir dir 0o755
    with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_counter = ref 0

let write_file_atomic path content =
  incr write_counter;
  let tmp = Printf.sprintf "%s.tmp.%d.%d" path (Unix.getpid ()) !write_counter in
  let fd = Unix.openfile tmp [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o644 in
  (try
     let n = Unix.write_substring fd content 0 (String.length content) in
     if n <> String.length content then
       raise (Unix.Unix_error (Unix.EIO, "write", path));
     Unix.fsync fd
   with e ->
     (try Unix.close fd with _ -> ());
     (try Unix.unlink tmp with _ -> ());
     raise e);
  Unix.close fd;
  Sys.rename tmp path

(* ---------- time ---------- *)
let is_leap_year y =
  (y mod 4 = 0 && y mod 100 <> 0) || (y mod 400 = 0)

let days_in_month y mo =
  match mo with
  | 1 | 3 | 5 | 7 | 8 | 10 | 12 -> 31
  | 4 | 6 | 9 | 11 -> 30
  | 2 -> if is_leap_year y then 29 else 28
  | _ -> 0

(* Civil UTC date/time -> integer Unix epoch seconds (Howard Hinnant's civil algorithm). *)
let civil_to_epoch_int ~y ~mo ~d ~hh ~mi ~ss =
  let y = if mo <= 2 then y - 1 else y in
  let era = (if y >= 0 then y else y - 399) / 400 in
  let yoe = y - era * 400 in
  let mp = (mo + 9) mod 12 in
  let doy = (153 * mp + 2) / 5 + d - 1 in
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy in
  let days = era * 146097 + doe - 719468 in
  ((days * 24 + hh) * 60 + mi) * 60 + ss

(* Parse YYYY-MM-DD (if allow_date), YYYY-MM-DDTHH:MM:SSZ, or
   YYYY-MM-DDTHH:MM:SS±HH:MM into exact integer UTC Unix epoch seconds. *)
let parse_iso_int ~allow_date ~allow_offset ~end_of_day s =
  let digit i =
    let c = s.[i] in
    if c < '0' || c > '9' then raise Exit
    else Char.code c - Char.code '0' in
  let num i n =
    let rec go k acc =
      if k = n then acc else go (k + 1) (acc * 10 + digit (i + k)) in
    go 0 0 in
  let len = String.length s in
  try
    if len < 10 || s.[4] <> '-' || s.[7] <> '-' then None
    else
      let y = num 0 4 and mo = num 5 2 and d = num 8 2 in
      if mo < 1 || mo > 12 || d < 1 || d > days_in_month y mo then None
      else if len = 10 then
        if not allow_date then None
        else if end_of_day then
          Some (civil_to_epoch_int ~y ~mo ~d ~hh:23 ~mi:59 ~ss:59)
        else
          Some (civil_to_epoch_int ~y ~mo ~d ~hh:0 ~mi:0 ~ss:0)
      else if (len = 20 || (allow_offset && len = 25))
              && s.[10] = 'T'
              && s.[13] = ':' && s.[16] = ':' then
        let hh = num 11 2 and mi = num 14 2 and ss = num 17 2 in
        if hh > 23 || mi > 59 || ss > 60 then None
        else if len = 20 then
          if s.[19] = 'Z' || (allow_offset && s.[19] = 'z') then
            Some (civil_to_epoch_int ~y ~mo ~d ~hh ~mi ~ss)
          else None
        else
          let sign_c = s.[19] in
          if (sign_c <> '+' && sign_c <> '-') || s.[22] <> ':' then None
          else
            let oh = num 20 2 and om = num 23 2 in
            if oh > 23 || om > 59 then None
            else
              let offset_s = (oh * 60 + om) * 60 in
              let local_s = civil_to_epoch_int ~y ~mo ~d ~hh ~mi ~ss in
              let utc_s =
                if sign_c = '+' then local_s - offset_s else local_s + offset_s in
              Some utc_s
      else None
  with Exit | Invalid_argument _ -> None

let epoch_int_of_iso_or_date ~end_of_day s =
  parse_iso_int ~allow_date:true ~allow_offset:true ~end_of_day s

(* UTC ISO-8601 (YYYY-MM-DDTHH:MM:SSZ) -> float epoch seconds. *)
let epoch_of_iso s =
  Option.map float_of_int (parse_iso_int ~allow_date:false ~allow_offset:false ~end_of_day:false s)

(* ---------- total Yojson helpers ---------- *)
let member key j =
  match j with
  | `Assoc fs -> (match List.assoc_opt key fs with Some v -> v | None -> `Null)
  | _ -> `Null

let get_str_opt j key =
  match member key j with `String s -> Some s | _ -> None

let get_str j key default =
  match member key j with `String s -> s | _ -> default

let get_int_opt j key =
  match member key j with `Int n -> Some n | _ -> None

let get_int j key default =
  match member key j with `Int n -> n | _ -> default

let get_bool j key default =
  match member key j with `Bool b -> b | _ -> default

let get_obj j key =
  match member key j with `Assoc _ as o -> Some o | _ -> None
