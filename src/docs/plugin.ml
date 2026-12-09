(* The plugin's entry: loaded at cesia doc, at the first call of Doc, DocNames, DocEntry or of std/program, or at the load
   of a module with annotations, it gives the binary their code. *)
let () =
  Tooling.docs :=
    Some
      { natives =
          [ "Doc", Browse.doc; "DocNames", Browse.doc_names; "DocEntry", Browse.doc_entry; "Collected", Program.collected;
            "Notes", Program.notes; "Params", Program.params; "Packages", Program.packages; "Definitions", Definitions.definitions ];
        command = Browse.command;
        wrap = Program.wrap }
