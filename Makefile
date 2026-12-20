# Top-level convenience targets.
lint:
	$(MAKE) -C tb/cpu lint

gate-cpu:
	$(MAKE) -C tb/cpu gate

.PHONY: lint gate-cpu
