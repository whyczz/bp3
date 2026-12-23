open Store

let version = "topic-count-v1"
let rule = "conference-rule-v1"
let nearest = "overlap-v1"

(* One vote per distinct ASCII word. Bound the work before tokenization,
   then keep the first 64 distinct words in lexical order. *)
let tokens input =
  String.sub input 0 (min 4096 (String.length input))
  |> String.lowercase_ascii
  |> String.map (function 'a'..'z' | '0'..'9' as c -> c | _ -> ' ')
  |> String.split_on_char ' '
  |> List.filter (fun s -> s<>"" && String.length s<=48)
  |> List.sort_uniq String.compare
  |> List.take 64

let fixed labels words =
  let label = if List.mem "conference" words then "events" else "unknown" in
  if List.mem label labels then Proposed [label] else Abstain

let lookup examples words =
  let best (score,prediction) (prior,answer) =
    let common = List.fold_left (fun n w -> if List.mem w words then n+1 else n) 0 prior in
    if common>score then common,Proposed answer
    else if common=score then score,Abstain
    else score,prediction in
  snd (List.fold_left best (0,Abstain) examples)

module Words = Map.Make(String)
type t = (int * int list) Words.t

let encode model =
  let entry (word,(total,hits)) =
    `List [`String word;`Int total;`List (List.map (fun n -> `Int n) hits)] in
  Yojson.Safe.to_string (`List (List.map entry (Words.bindings model)))

let decode labels raw =
  let open Sql in
  let entry = function
    | `List [`String word;`Int total;`List hits]
      when total>0 && total<=256 && List.length hits=List.length labels ->
        let+ counts = traverse (function
          | `Int n when n>=0 && n<=total -> Ok n | _ -> Error Storage) hits in
        word,(total,counts)
    | _ -> Error Storage in
  match Yojson.Safe.from_string raw with
  | `List words when List.length words<=256 ->
      let* rows = traverse entry words in
      let model = Words.of_list rows in
      if encode model=raw then Ok model else Error Storage
  | _ | exception Yojson.Json_error _ -> Error Storage

(* Each column counts documents tagged with one label, in the immutable
   descriptor order. The vocabulary never sees test words. *)
let fit labels examples =
  let vocabulary = List.concat_map fst examples |> List.sort_uniq String.compare |> List.take 256 in
  let count word =
    let answers = List.filter_map (fun (words,a) ->
      if List.mem word words then Some a else None) examples in
    let hits label = List.fold_left (fun n a -> if List.mem label a then n+1 else n) 0 answers in
    List.length answers,List.map hits labels in
  List.fold_left (fun model w -> Words.add w (count w) model) Words.empty vocabulary

(* Add-one smoothing: (hits+1)/(total+2) > 1/2. An exact tie abstains.
   Unknown is a standalone answer, never a tag on a known topic. *)
let predict labels model words =
  let add (total,hits) (n,counts) = total+n,List.map2 (+) hits counts in
  let total,hits = List.filter_map (fun w -> Words.find_opt w model) words
    |> List.fold_left add (0,List.map (fun _ -> 0) labels) in
  let topics = List.combine labels hits |> List.filter_map (fun (label,n) ->
    if 2*(n+1)>total+2 then Some label else None) in
  match topics with
  | [] -> Abstain
  | ["unknown"] -> Proposed topics
  | _ -> Proposed (List.filter ((<>) "unknown") topics)
