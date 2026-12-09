CC      ?= cc
CFLAGS  ?= -O2 -g -Wall -Wextra -Wno-unused-parameter
LDLIBS  += -pthread

WORKLOADS   := $(patsubst workloads/%.c,bin/lab-%,$(wildcard workloads/*.c))
EXP_SRCS    := $(wildcard experiments/*/*.c)

all: $(WORKLOADS) $(addprefix bin/exp-,$(basename $(notdir $(EXP_SRCS))))

bin/lab-%: workloads/%.c workloads/common.h | bin
	$(CC) $(CFLAGS) -pthread -o $@ $< $(LDLIBS)

# experiments/<name>/<bench>.c -> bin/exp-<bench>
define exp_rule
bin/exp-$(basename $(notdir $(1))): $(1) workloads/common.h | bin
	$$(CC) $$(CFLAGS) -Iworkloads -pthread -o $$@ $$< $$(LDLIBS)
endef
$(foreach s,$(EXP_SRCS),$(eval $(call exp_rule,$(s))))

bin:
	mkdir -p bin

clean:
	rm -rf bin

check:
	bash -n lab lib/scenario.sh scenarios/*.sh experiments/*/run.sh
	@command -v shellcheck >/dev/null && shellcheck -x -S warning lab lib/scenario.sh || true

.PHONY: all clean check
