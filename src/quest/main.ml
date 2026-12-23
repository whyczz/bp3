(* bp3 — thin executable entrypoint; CLI dispatch lives in src/cli/bp3_cli.ml. *)
let () = exit (Bp3_cli.main (List.tl (Array.to_list Sys.argv)))
