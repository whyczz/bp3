type entry = {
  target : Store.stamp;
  disposition : Store.disposition;
  reason : string;
  at : int;
}
type group = { focus : entry; count : int }
type digest = { attention : group list; spots : group list }
type row = { stamp : Store.stamp; original : string; proposal : string; suggestion : string; answer : string }
type card = { parent : string; boundary : int; rows : row list }
type change = Split of string | Merge_next | Relabel of string
type mode = Browse | Help | Editing of change | Confirm of change
type action = Stay of mode | Save of change | Skip | Next | Previous | Switch | Quit

let rank = function
  | Store.Cannot_judge -> 0 | Uncertain -> 1 | Flagged -> 2 | Routine -> 3

let digest ~as_of ~max_age ~limit ~samples ~seed observations =
  let entries = observations |> List.filter_map (fun ((a:_ Store.assessment),at) ->
    if at < 0 || at > as_of then None else
    Some {target=a.displayed;disposition=a.disposition;reason=a.reason;at}) in
  let routine,flags = List.partition (fun x -> x.disposition=Routine) entries in
  let key x = rank x.disposition,x.reason in
  let order x = key x, -x.at,x.target in
  let rec group acc = function
    | [] -> acc
    | x::rest ->
        let rec collect n = function
          | y::ys when key x = key y -> collect (n+1) ys
          | others -> group ({focus=x;count=n}::acc) others in
        collect 1 rest in
  let priority g = rank g.focus.disposition, -g.count, -g.focus.at,g.focus.target in
  let sorted f = List.sort (fun x y -> compare (f x) (f y)) in
  let attention = flags |> sorted order |> group [] |> sorted priority
    |> List.take (max 0 limit) in
  let spots = routine |> List.filter (fun x -> as_of-x.at <= max_age)
    |> sorted (fun x -> Hashtbl.seeded_hash seed x.target,x.target)
    |> List.take (max 0 samples) |> List.map (fun focus -> {focus;count=1}) in
  {attention;spots}

let step mode key =
  let open Review in
  match mode,key with
  | _,Esc -> Stay Browse
  | Editing change,_ ->
      let text,update = match change with
        | Split s -> s,(fun x -> Split x)
        | Relabel s -> s,(fun x -> Relabel x)
        | Merge_next -> "",(fun _ -> Merge_next) in
      (match key with
       | Enter when String.trim text<>"" -> Stay (Confirm change)
       | Backspace when text<>"" -> Stay (Editing (update (String.sub text 0 (String.length text-1))))
       | Char (' '..'~' as ch) when String.length text < 256 ->
           Stay (Editing (update (text ^ String.make 1 ch)))
       | _ -> Stay mode)
  | Confirm change,Char 'y' -> Save change
  | Confirm _,_ -> Stay Browse
  | Help,Char '?' -> Stay Browse
  | Help,_ -> Stay Help
  | Browse,Char '?' -> Stay Help
  | Browse,Char 'q' -> Quit
  | Browse,Char 'j' -> Next
  | Browse,Char 'k' -> Previous
  | Browse,Char 'x' -> Skip
  | Browse,Char 't' -> Switch
  | Browse,Char 's' -> Stay (Editing (Split ""))
  | Browse,Char 'e' -> Stay (Editing (Relabel ""))
  | Browse,Char 'm' -> Stay (Confirm Merge_next)
  | Browse,_ -> Stay Browse

let render ~columns g card mode =
  let category = match g.focus.disposition with
    | Cannot_judge -> "Cannot judge" | Uncertain -> "Uncertain"
    | Flagged -> "Flagged" | Routine -> "Spot check" in
  let row r =
    [Printf.sprintf "%s %S" (if r.stamp=g.focus.target then ">" else " ") r.original;
     Printf.sprintf "proposal: %S" r.proposal; Printf.sprintf "suggested: %S" r.suggestion;
     Printf.sprintf "owner: %S" r.answer] in
  let describe = function
    | Relabel s -> Printf.sprintf "topics: %S" s
    | Split s -> Printf.sprintf "split at byte: %S" s
    | Merge_next -> "merge with next row" in
  let controls = match mode with
    | Browse -> "[j/k] move [s] split [m] merge [e] edit [x] skip [t] spots/flags [?] help [q] quit"
    | Help -> "Only y confirms. Split at byte offset. Enter comma-separated labels. Esc back."
    | Editing c -> describe c ^ " [Enter] stage [Esc] cancel"
    | Confirm c -> describe c ^ " [y] confirm [Esc] cancel" in
  Layout.layout columns ([Printf.sprintf "%S  %s x%d" card.parent category g.count;
    Printf.sprintf "why: %S" g.focus.reason] @ List.concat_map row card.rows @ [controls])

let run digest ~load ~save ~display ~read ~columns =
  let ( let* ) = Result.bind in
  let rec select active other index =
    match active with
    | [] when other=[] -> Ok ()
    | [] -> select other [] 0
    | _ ->
        let index = max 0 (min index (List.length active-1)) in
        let g = List.nth active index in
        let stamp = g.focus.target in
        let* card = load stamp in
        if not (List.exists (fun r -> r.stamp=stamp) card.rows) then Error Store.Stale else
        let advance ?(merged=false) () =
          let rec consumed = function
            | r::next::_ when r.stamp=stamp -> Some next.stamp
            | _::rest -> consumed rest
            | [] -> None in
          let neighbor = if merged then consumed card.rows else None in
          let keep x = x.focus.target<>stamp && Some x.focus.target<>neighbor in
          select (List.filter keep active) (List.filter keep other) index in
        let rec edit mode =
          display (render ~columns g card mode);
          match Option.fold ~none:Quit ~some:(step mode) (read ()) with
          | Stay next -> edit next
          | Quit -> Ok ()
          | Skip -> advance ()
          | Next -> select active other (index+1)
          | Previous -> select active other (index-1)
          | Switch when other<>[] -> select other active 0
          | Switch -> edit Browse
          | Save change ->
              let* () = save card stamp change in
              advance ~merged:(change=Merge_next) () in
        edit Browse in
  select digest.attention digest.spots 0

let terminal use =
  if not (Unix.isatty Unix.stdin && Unix.isatty Unix.stdout) then Error Review.Not_interactive
  else
    let rec protect = function
      | signal::rest ->
          let prior = Sys.signal signal (Sys.Signal_handle (fun _ -> raise Sys.Break)) in
          Fun.protect ~finally:(fun () -> Sys.set_signal signal prior) (fun () -> protect rest)
      | [] ->
          let saved = Unix.tcgetattr Unix.stdin in
          let set = Unix.tcsetattr Unix.stdin Unix.TCSANOW in
          Fun.protect ~finally:(fun () -> set saved) (fun () ->
            set {saved with c_icanon=false;c_echo=false;c_echonl=false;
                            c_isig=true;c_vmin=1;c_vtime=0};
            Ok (use ())) in
    protect [Sys.sigint;Sys.sigterm;Sys.sighup]
