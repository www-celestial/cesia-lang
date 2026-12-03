(* The plugin's entry: loaded at cesia doc or at the first call of Doc, DocNames or DocEntry, it gives the binary their
   code. *)
let () =
  Tooling.docs :=
    Some { natives = [ "Doc", Browse.doc; "DocNames", Browse.doc_names; "DocEntry", Browse.doc_entry ]; command = Browse.command }
