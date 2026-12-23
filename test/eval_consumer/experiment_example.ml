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

let run = function
  | "create" ->
      with_store (fun b t ->
        ok (activate b ~at:1 ~authorized:true);
        let cohort = [approved b "earlier" 1;approved b "later" 12] in
        ok (authorize t ~enabled:true);
        let s = ok (reserve t ~cutoff:10 cohort) in
        ok (publish t (ok (fit t s)));
        assert (predict t "setup"=Ok Abstain);
        ok (promote t s (Owner_selected (id s))))
  | "restart" ->
      with_store (fun b t ->
        assert (predict t "setup"=Ok (Proposed ["trade"]));
        let x = List.hd (snd (ok (projection b ~event:"earlier"))) in
        ignore (ok (save_expected b x.stamp ~valid_answer:(fun _ -> false)
          ~preview:(fun _ _ _ _ -> None) Withdraw));
        assert (predict t "setup"=Ok Abstain));
      with_store (fun _ t -> assert (predict t "setup"=Ok Abstain));
      print_endline "synthetic: selected trade -> withdraw -> restart abstains"
  | _ -> failwith "unknown phase"
