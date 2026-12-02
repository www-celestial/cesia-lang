(** What a running server tells of itself: [std/log], a JSON object per line, and [std/metrics], the counters and
    histograms that Prometheus reads. *)
open Cesia

(** [log.Info], [log.Warn] and [log.Error]. *)
val log_natives : (string * Types.t) list

(** The cells of the metrics in the memory that the workers of a server share: the first of a series by its kind (1 a
    counter, 2 a histogram) and its name and labels (NAME\000LABELS), made if new, -1 if there's no room; an addition to
    a cell of this worker; every series made, its name, labels, kind and cells summed over the workers. *)
type cells = { series : int -> string -> int; bump : int -> float -> unit; scrape : unit -> (string * string * int * float array) list }

(** [metrics.Add], [metrics.Observe], [metrics.Limit] and [metrics.Text], with their own counts: one set for each program.
    With [shared] cells, each count is added there too, and a scrape gives the sums of every worker. *)
val natives : ?shared:cells option Lazy.t -> unit -> (string * Types.t) list

(** std/otel's hooks: [Some (world, f)] once its [onLog] or [onEngine] set them. *)
val log_hook : (Types.world * Types.t) option ref
val engine_hook : (Types.world * Types.t) option ref

(** std/otel's private natives: [context], [setContext], [onLog], [onEngine]. *)
val otel_natives : (string * Types.t) list
