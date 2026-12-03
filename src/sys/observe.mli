(** What a running server tells of itself: [std/log], a JSON object per line, and [std/metrics], the counters and
    histograms that Prometheus reads. *)
open Cesia

(** [log.Info], [log.Warn] and [log.Error]. *)
val log_natives : (string * Types.t) list

(** A counter, or a histogram's counts, sum and number, with its first cell in the workers' shared memory (else -1). *)
type series = Count of float ref * int | Spread of { counts : int array; mutable sum : float; mutable n : int; cell : int }

(** The metrics' cells in the workers' shared memory: [series kind text] (1 a counter, 2 a histogram; NAME\000LABELS),
    its first, made if new (-1: no room); [bump] adds in this worker's; [scrape], every family summed over the workers. *)
type cells = { series : int -> string -> int; bump : int -> float -> unit; scrape : unit -> (string * string * (string * series) list) list }

(** [metrics.Add], [metrics.Observe], [metrics.Limit] and [metrics.Text]: one set for each program, and in [shared] cells. *)
val natives : ?shared:cells option Lazy.t -> unit -> (string * Types.t) list

(** std/otel's hooks: [Some (world, f)] once its [onLog] or [onEngine] set them. *)
val log_hook : (Types.world * Types.t) option ref
val engine_hook : (Types.world * Types.t) option ref

(** std/otel's private natives: [context], [setContext], [onLog], [onEngine]. *)
val otel_natives : (string * Types.t) list
