(* The plugin's entry: loaded at cesia doc or at the first call of Doc, DocNames, DocEntry, Uses, Reads or SameTree, it gives
   the binary their code. *)
let () =
  Tooling.docs :=
    Some
      { natives =
          [ "Doc", Browse.doc; "DocNames", Browse.doc_names; "DocEntry", Browse.doc_entry; "Uses", Sources.uses;
            "Reads", Sources.reads; "SameTree", Sources.same_tree ];
        command = Browse.command }
