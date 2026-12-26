open Bp3.Taste
open Store
open Experiment

let ok = Result.get_ok
let draft : Descriptor.t = {
  name="cap.topics"; version=1; purpose="synthetic"; event="committed";
  projection="message"; review="topics"; input=Shape Text; context=Shape Text;
  proposal=Shape (List Text); answer=Shape (List Text);
  vocabulary={version=1;labels=["trade";"events";"unknown"]}; exclusions=[]
}

let with_store f =
  let path = Filename.concat (Sys.getcwd ()) "experiment.sqlite" in
  let db = ok (open_profile ~path ~host:"cap" ~profile:"synthetic") in
  Fun.protect ~finally:(fun () -> close db) (fun () ->
    ok (define db draft);
    let b = ok (bind db draft {events=[draft.event]; projection=draft.projection;
      review=draft.review;input=Text;context=Text;proposal=List Text;answer=List Text;
      vocabulary=draft.vocabulary}) in
    f b (local b))

let approved b family at =
  let src = {event=family;family;source_version=1;position=Some at} in
  assert (record b src [{input="trade setup";key="whole";context=""}]=Ok Created);
  let x = List.hd (snd (ok (projection b ~event:family))) in
  let preview = {Review.prompt=x.item.input;preferred="trade";rejected=None} in
  let stamp = ok (save_expected b x.stamp ~valid_answer:((=) ["trade"])
      ~preview:(fun _ _ _ _ -> Some preview)
      (Save (["trade"],Some {purpose=Local_training;preview}))) in
  {stamp;available_at=Some at}

(* A sink keyed by material snapshot, durable independently of the store. *)
let deliver r =
  let path = "notice-" ^ r.key in
  if not (Sys.file_exists path) then
    Out_channel.with_open_bin path (fun ch -> output_string ch r.key);
  true

let run = function
  | "create" ->
      with_store (fun b t ->
        ok (activate b ~at:1 ~authorized:true);
        let cohort = [approved b "earlier" 1;approved b "later" 12] in
        ok (authorize t ~enabled:true);
        let s = ok (reserve t ~cutoff:10 cohort) in
        ignore (ok (fit t s));
        (* Drop the scored value, then resume using only the snapshot ID. *)
        assert (resume t (id s)=Ok (Published (id s)));
        assert (after_review t ~cutoff:10 cohort=Ok (Unchanged (id s)));
        assert (dispatch t (id s) ~sink:(fun r -> ignore (deliver r); false)=Ok Retry);
        assert (predict t "setup"=Ok Abstain);
        ok (promote t s (Owner_selected (id s))))
  | "restart" ->
      with_store (fun b t ->
        let key = match (ok (status t)).latest with
          | Ready r -> r.key | _ -> failwith "expected published result" in
        assert (resume t key=Ok (Unchanged key));
        assert (dispatch t key ~sink:deliver=Ok Acknowledged);
        assert (dispatch t key ~sink:(fun _ -> assert false)=Ok Already_delivered);
        let notices = Sys.readdir "." |> Array.to_list
          |> List.filter (String.starts_with ~prefix:"notice-") in
        assert (notices=["notice-" ^ key]);
        assert (predict t "setup"=Ok (Proposed ["trade"]));
        let x = List.hd (snd (ok (projection b ~event:"earlier"))) in
        ignore (ok (save_expected b x.stamp ~valid_answer:(fun _ -> false)
          ~preview:(fun _ _ _ _ -> None) Withdraw));
        assert (predict t "setup"=Ok Abstain));
      with_store (fun _ t -> assert (predict t "setup"=Ok Abstain));
      print_endline "synthetic: one report and notice; selected trade -> withdraw -> restart abstains"
  | _ -> failwith "unknown phase"
