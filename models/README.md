# Host state machine models

Each Quint model describes a Swift host state machine. Run the models and replay their
traces with `blueprint run test-models` after `npm ci --prefix models`.

See [Model the host's state machines](../docs/checking.adoc#model-the-hosts-state-machines)
and [The models](../docs/conventions.adoc#the-models) in the manual.

Register each model in `host/tests/ItfTrace.swift` with its Swift replay driver
or as `.witnessOnly`. A witness-only model cannot have saved traces.
