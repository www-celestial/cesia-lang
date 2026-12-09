(** All error messages, in English. *)

type t = { text : string; hint : string option }

val plain : string -> t

(** The head of every error that Cesia shows, by cesia run, cesia check, the prompt and the debugger alike: its place,
    then its text. [at ~file:"app.ce" ~line:3 ~col:5 "Name \"x\" doesn't exist."] gives
    [app.ce:3:5: Name "x" doesn't exist.]. Code typed at a prompt has the file [<prompt>]. *)
val at : file:string -> line:int -> col:int -> string -> string
val invalid_utf8 : t
val unexpected_char : char -> t
val text_not_closed : t
val text_doubled_quote : t
val comment_not_closed : t
val comment_dashes : t
val arrow_outside : t
val number_too_big : string -> t
val expected : string -> string -> t
val too_nested : t

(** An if whose branch before its else is empty. *)
val empty_branch : t
val colon_range : t
val cant_assign : t
val break_outside : t
val underscore_name : string -> string -> string -> t
val private_member : string -> t
val near : string -> string list -> string option
val undefined : ?near:string -> string -> t

(** Annotations: a label above what isn't a definition at the top of a file; @Name() or @x.y.z; an unknown target. *)
val note_place : t
val note_form : t
val note_target : t

(** [moved name p]: a name of std/p written without its package, as Print for io.Print. *)
val package_unused : string -> t
val moved : string -> string -> t

(** [hides_package name]: a variable, a parameter, a function or a pattern of a file is named as a package it uses. *)
val hides_package : string -> t

(** A pattern that names no struct the file sees. *)
val pattern_struct : string -> t
val method_foreign : t
val method_no_struct : string -> t

(** [package_twice name other line]: the other place that defines this name. *)
val package_twice : string -> string -> int -> t

val method_nested : t
val method_both : string -> string -> t
val method_field : string -> string -> t
val method_uncalled : string -> string -> t
val static_on_value : string -> string -> t
val needs_object : string -> string -> t
val no_static : string -> string -> t
val no_member : string -> string -> t
val unset : string -> t

(** [binary "add" a "and" b is_text]: [is_text] adds the hint about texts. *)
val binary : string -> string -> string -> string -> bool -> t

val overflow : string -> string -> string -> t
val overflow_neg : string -> t
val div_zero : string -> t

(** A relative path, where the current folder was removed by another process. *)
val cwd_gone : string -> t
val negate : string -> t
val compare_op : string -> string -> string -> t
val condition : string -> t
val not_function : string -> t
val arg_count : string -> string -> int -> t
val want_int : string -> string -> t

(** [date_outside x]: date.Local of a time that no clock of the system can place. *)
val date_outside : float -> t

(** [random_range low high]: random.Int(low, high) with low above high, or a range wider than an Int. *)
val random_range : int -> int -> t
val limit : string -> t
val too_many : string -> int -> int -> t
val missing_arg : string -> string -> t
val unknown_arg : string -> string -> t
val duplicate_arg : string -> string -> t
val duplicate : string -> t
val assign_function : string -> t
val return_outside : t
val range_bound : string -> t
val index_type : string -> t
val index_outside : int -> int -> t

(** [text_outside i n unit]: an index outside a text of [n] characters or bytes, as [unit] says. *)
val text_outside : int -> int -> string -> t
val index_outside2 : int -> int -> int -> int -> t

(** The indexes and the sizes of an array of three dimensions or more. *)
val index_outside_nd : int array -> int array -> t

val index_slice_nd : int -> t
val semis_in_array : t
val index_write : t
val index_value : string -> t
val mask_size : int -> int -> t
val cant_loop : string -> t
val cant_in : string -> t
val rows_differ : t
val bad_size : string -> string -> t
val reshape_size : int -> int array -> t
val reshape_shape : string -> t

(** [dim_outside name n a]: the dimension [a] given to [name] isn't one of the [n] of the array. *)
val dim_outside : string -> int -> string -> t

val too_many_dims : int -> t
val two_dims : string -> int -> t

(** The sizes of the two arrays. *)
val shape : int array -> int array -> t
val matmul_shape : int -> int -> int -> int -> t
val need_number : string -> string -> t
val clamp_bounds : string -> string -> t

(** The private method len of a struct, which value.Len calls, gave something else than an integer. *)
val len_result : string -> string -> t

(** [decimals_count v]: text.Decimals(n, x) with an n that isn't a whole number from 0 to 20. *)
val decimals_count : string -> t

(** [text_most v]: value.Text(x, most) with a most that isn't a whole number of 1 or more. *)
val text_most : string -> t
val no_field : string -> t
val named_field : string -> string -> t
val from_missing : string -> string -> t
val from_twice : string -> string -> string -> string -> t
val from_static : string -> t
val fields_of : string -> t
val from_private : string -> t
val field_of : string -> string -> t
val struct_nested : t
val struct_not_field : t
val struct_line : t
val lambda_type : t
val no_type : string -> t
val interface_nested : t
val interface_not_method : t
val interface_body : t
val interface_line : t
val interface_default : t
val interface_call : string -> t

(** [method_two a b name found]: two interfaces give a method of that name to a value that meets both. *)
val method_two : string -> string -> string -> string -> t

(** [wrong_type fname name want found]: a value of the wrong type for a parameter or a field. *)
val wrong_type : string -> string -> string -> string -> t

(** [wrong_result fname want found]: a value of the wrong type for the return type of a function. *)
val wrong_result : string -> string -> string -> t

(** [result_plain name]: cesia check, a call that gives an Ok or an Err used as a plain value. *)
val result_plain : string -> t

(** [result_dropped name]: cesia check, a call that gives an Ok or an Err as a statement, its value lost. *)
val result_dropped : string -> t

(** [missing_bang fname type]: cesia check, a typed function that can give an Err without a [!] after its type. *)
val missing_bang : string -> string -> t

(** [use_broken upath at]: cesia check, a used package with an error at [at]. *)
val use_broken : string -> string -> t

(** A [!] after the type of a parameter or a field: only a result can be one. *)
val bang_value : t

(** The name with its article: [an Int], [a Point]. *)
val article : string -> string
val destructure_array : int -> int -> t
val destructure_struct : string -> t
val destructure_value : string -> t
(** The array has that many dimensions. *)
val index_count : int -> t
val it_assign : t
val no_match : string -> t
val assertion : t
val use_nested : t
val use_cycle : t
val cache_damaged : t

(** [use_quoted path]: the hint shows that path from the root. *)
val use_quoted : string -> t

val use_relative : t
val use_empty : string -> t

(** [use_same name other line]: two uses of a file give one name. *)
val use_same : string -> string -> int -> t

(** [use_both name folder]: a package named like a module of the binary. *)

val use_missing : string -> t

(** [use_std name]: [use csv], [use pkg/csv] or [use sys], written before std/. [use_path name folder]: [use shapes] for a
    folder of the project, whose use is its path from the root. *)
val use_std : string -> t
val use_path : string -> string -> t

(** [source_missing dir], [source_outside dir]: a folder of [src] in cesia.toml. *)
val source_missing : string -> t

val source_outside : string -> t

(** [cesia_needed needed this]: [cesia = "0.3"] in cesia.toml, read by Cesia [0.2.0]. *)
val cesia_needed : string -> string -> t

(** What [cesia] in cesia.toml holds, for {!project_type}. *)
val cesia_not_version : string

(** [changed_by_hand path], [not_installed folder]: a file of std/ or deps/ against cesia.lock. *)
val changed_by_hand : string -> t

val not_installed : string -> t

(** [use_dep upath]: [use deps/x/y], with no package. *)
val use_dep : string -> t
val no_name : string -> string -> t

(** use x {B as C}: B missing (with a near name), x.B written, braces after code, C given a value, B as c, C never read. *)
val import_missing : string -> string -> string option -> t
val import_qualified : string -> string -> string -> t
val import_late : t
val import_hides : string -> string -> int -> t
val import_capital : string -> string -> t
val import_unread : string -> t
val exit_code : string -> t
val denied : string -> string option -> t

(** [need_struct name a]: a struct was wanted, as by gen.Of. *)
val need_struct : string -> string -> t

(** A name of std/test or std/gen outside cesia test. *)
val test_only : t

(** A failed property of test.ForAll: [test_case i n] the case that failed, or [test_saved_case] the saved one, then
    [test_shrunk from until] the draws before and after shrinking; [test_panic] a panic in it; [test_replay path seed] how
    to run the same cases again. *)
val test_case : int -> int -> string
val test_saved_case : string
val test_shrunk : int -> int -> string
val test_panic : string -> string
val test_replay : string -> int -> string

(** cesia test file.ce:isName names no test of the file, which has these. *)
val test_unknown : string -> string -> string list -> string

(** A test, an example or the load of a file under test called sys.Exit with this code. *)
val test_exit : int -> string

(** The last line of cesia test: how many passed and failed, and the seed when a property ran. *)
val test_summary : int -> int -> int option -> string

(** Under a failed test: its snapshot [k] is new, or changed. *)
val snapshot_new : int -> string
val snapshot_changed : int -> string

(** cesia test or build without its plugin, and why: [no_plugin "test" "cesia_testing.cmxs" reason]. *)
val no_plugin : string -> string -> string -> string
val wasm_unsupported : string -> t
val wasm_overwrite : string -> string

(** The end of the first line of a failed test: [test_part i n] names the part of its verdict that failed, [test_question line]
    the ? that gave its Err. *)
val test_part : int -> int -> string
val test_question : int -> string

(** The hints under a failed test: two floats equal but for their last bits, a tolerance relative to 0, and an array of Bools
    where one Bool was meant. *)
val test_last_bits : string -> string -> string
val test_rel_zero : string
val test_bools : string

(** Under net=own, a connection to what isn't an open listener of the program, or to a name. *)
val not_own : string -> t

(** A test past its time, of so many seconds. *)
val test_timeout : float -> t

(** Under a failed test: the Temp folder it kept. *)
val test_temp : string -> string

(** [near_tolerance name v]: a tolerance of math.Near that is no number of 0 or more. *)
val near_tolerance : string -> string -> t

(** A listen on an address that other machines reach, under a grant for this machine only. *)
val listen_denied : string -> int -> t

val reload_use : t
val use_unreadable : string -> t
val range_too_long : t
val no_on_stop : t
val no_main : t
val bad_answer : string -> t
val need_frame : string -> t
val debug_plugin : string -> t
val docs_plugin : string -> t
val need_text : string -> string -> t

(** [need_flag param a]: an optional parameter that is true or false, as fold = of text.ByteFind. *)
val need_flag : string -> string -> t

(** [need_mode name a]: a mode of the permission bits, 0 to 4095, as sys.Chmod takes it. *)
val need_mode : string -> string -> t

(** [need_group name a]: a group of the system, as sys.Stat gives it. *)
val need_group : string -> string -> t

(** A mode for a private file that others could read, write or run. *)
val private_mode : int -> t
val empty_array : string -> t

(** The texts of the command line. *)
val usage : string
val cant_read : string -> string
val unknown_permission : string -> string option -> string
val invalid_permission : string -> string
val invalid_size : string -> string
val invalid_limit : string -> string
val invalid_seed : string -> string
val unknown_limit : string -> string option -> string
val unknown_word : string -> string -> string option -> string
val internal : string -> string

(** The texts of the reader of cesia.toml. *)
val toml_utf8 : string
val toml_control : string
val toml_unsupported : string -> string
val toml_strings_only : string
val toml_expected : string -> string
val toml_string_open : string
val toml_array_open : string
val toml_escape : char -> string
val toml_twice : string -> string

(** The texts of cesia do. *)
val at_line : int -> string -> string
val project_no_file : string
val project_no_name : string
val project_no_task : string
val project_table : string -> string option -> string
val project_outside : string -> string
val project_field : string -> string -> string option -> string
val project_type : string -> string -> string -> string
val project_empty_run : string -> string
val project_both : string -> string
val project_without_file : string -> string -> string
val project_missing : string -> string -> string
val project_cycle : string -> string list -> string
val project_listed_needs : string list -> string
val project_bad_name : string -> string
val project_exists : string -> string
val project_created : string -> string
val project_no_such_task : string -> string
val project_group_words : string -> string
val project_cant_start : string -> string -> string

val need_count : string -> string -> t
val cant_sort : string -> string -> t
val need_char : string -> t
val need_byte : string -> t
val number_kind : string -> string -> t
val number_bytes : string -> int -> int -> t
val number_of : string -> int -> string -> t
val doc_missing : string -> string

(** [doc_moved name p]: cesia doc of a name of std/p written without its package, as Map for list.Map. *)
val doc_moved : string -> string -> string
val json_value : string -> t

(** A value nested past the depth that JSON is written to. *)
val json_nested : int -> t

(** A text that JSON can't hold: it isn't UTF-8. *)
val json_not_utf8 : t
val column_sizes : int -> int -> t
val need_groups : string -> t
val json_at : string -> int -> string
val json_unexpected : string
val json_short_escape : string
val json_hex_escape : string
val json_surrogate : string
val json_open_text : string
val json_bad_escape : string
val json_control : string
val json_digits : string
val json_large : string
val json_utf8 : string
val json_deep : string
val json_no_value : string
val json_no_comma_array : string
val json_key : string
val json_colon : string
val json_no_comma_object : string
val json_after : string
val regex_bad : string -> t
val process_ended : t
val need_process : string -> string -> t
val input_closed : t
val dict_key : string -> t
val dict_absent : ?near:string -> string -> t
val dict_index : t
val dict_pair : string -> t
val need_dict : string -> string -> t
val map_of_struct : string -> string -> t

val pattern_mismatch : string -> string -> t
val question_file : t

(** [sign_space sign]: a [?] or a [!] after a value, with a space before it. *)
val sign_space : string -> t
val hole_twice : t
val hole_alone : t
val block_line : t

(** The name of the function that a do block makes: errors show "function <do block>". *)
val do_block : string

(** A type error about the function of a do block, with the hint that says where the block goes, unless it has one. *)
val block_hint : t -> t

(** [sign_value sign a]: a [?] or a [!] after a value that is no result, named by [Value.describe]. *)
val sign_value : string -> string -> t

(** [bang_err text]: a [!] after an Err, the text of the error as [result.Unwrap] shows it. *)
val bang_err : string -> t
val need_task : string -> string -> t
val empty_text : string -> t
val need_array : string -> string -> t
val sparse_bad : string -> t
val ode_bad : t
val c_no_library : string -> string -> t
val c_no_function : string -> t
val c_type : string -> t
val c_void_arg : t
val c_slow_shape : t
val c_slow_line : int -> t
val c_too_many : int -> t
val c_no_ffi : t
val c_bad_signature : t
val c_need_struct : string -> t
val c_small_block : int -> int -> t
val c_need_callback : string -> t
val c_need_function : string -> t
val c_struct_empty : t
val c_struct_field : string -> t
val c_field_index : int -> int -> t
val c_need_layout : string -> string -> t
val c_variadic_type : string -> t
val c_callback_type : string -> t
val c_need_library : string -> t
(** A C function called back into Cesia outside a call bound with callsBack: what stops the program. *)
val c_callback_outside : t
val c_version : string -> t
val c_fit : string -> string -> t
val c_return_fit : string -> t
val c_need_integer : string -> string -> t
val c_need_number : string -> string -> t
val c_need_bool : string -> t
val c_need_ptr : string -> t
val c_need_text : string -> t
val c_size : string -> t
val c_offset : int -> int -> string -> t
val c_need_numbers : string -> t
val c_write_past : int -> int -> string -> int -> t
val c_need_offset : string -> t
val c_block_type : string -> string -> t
val c_need_block : string -> string -> t
val c_need_pointer : string -> t
val c_freed : t
val c_no_open_library : t
val c_zero_byte : t
val bad_duration : string -> string -> t
val io_failure : string -> string -> string -> t

(** The reason of an EOPNOTSUPP, as a pipe or a socket that a copy refuses, in the same words on every system: macOS
    gives them for a socket alone. *)
val not_supported : string
val need_socket : string -> string -> t
val need_port : string -> t
val socket_closed : t
val no_random : t
val too_many_sockets : t
val server_stopped : t
val log_fields : string -> t
val metric_labels : string -> t
val metric_name : string -> t
val metric_kind : string -> string -> t
val metric_negative : float -> t

(** What the supervisor of cesia run --workers says when a worker ends: its number and code; one that ends before any
    could accept, which stops them all; a new one of a HUP that ends or is late, which keeps the running ones. *)
val workers_ended : int -> int -> t
val workers_cant_start : int -> t
val workers_new_ended : int -> t
val workers_new_late : t
val invalid_workers : string -> string
val workers_watch : string
val workers_windows : string
val bad_char : string -> t
val need_size : string -> string -> t

(** A BLAKE2b of std/crypto asked for a size of hash out of 16 to 64 bytes. *)
val blake2b_size : t
val deadlock : t
(** A CSV separator that isn't one byte. *)
val csv_separator : string -> t

(** CSV whose quoted field, opened on that line, never closes. *)
val csv_open : int -> t
val rows_same_key : string -> string -> string -> t
val rows_cells : int -> int -> t
val sql_zero_byte : string -> t
val sql_need_handle : string -> string -> string -> t
val sql_closed : t
val sql_store_directory : t
val native_table : t
val native_public : string -> t

(** [engine_missing folder wanted found]: the folder of deps/ that holds no engine of this tag, or "" for the project's
    own; the tags of the engines it holds. *)
val engine_missing : string -> string -> string list -> t
val engine_lacks : string -> t
val engine_changed : string -> t
val engine_refused : string -> string -> t

(** [engine_names path missing extra]: the natives of cesia.toml that an engine doesn't register, and those it adds. *)
val engine_names : string -> string list -> string list -> t

(** A function of Cesia_v1 called where it can't be: what was wrong. *)
val engine_misuse : string -> t

(** An error of the system that a native let out, as a panic: the system's words. *)
val stray : string -> t

val native_raised : string -> string -> t
val native_needs : string -> string -> string -> t
val sql_plugin : string -> t
val sql_no_statement : t
val sql_statements : t
val sql_bad_param : int -> string -> t
val sql_param_count : int -> int -> t
val sql_batch : string -> t
val sql_int_past : string -> t
val need_channel : string -> string -> t
val bad_timeout : string -> t
val receive_timeout : t
val wait_timeout : t
val cancelled : t
val send_closed : t
val closed_twice : t
val channel_closed : t
val select_timeout : t
val need_channels : string -> t
val channel_size : string -> t
val need_fiber : string -> string -> string -> t
val ring_size : string -> t
val no_shared : string -> string -> t
val table_most : string -> t
val admit_rates : string -> t
val sql_db_closed : t
val sql_pool : float -> t
val sql_pool_size : string -> t
val sql_uri : string -> t
val c_sqlite : string -> t
