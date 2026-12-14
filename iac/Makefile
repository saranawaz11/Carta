# Usage: make <init|plan|apply|output|fmt|validate> STACK=<bootstrap|dns|artifacts|audit|dev|prod>
# Apply always uses the plan saved by the last `make plan` for that stack.
STACK ?=
DIR   := $(if $(filter dev prod,$(STACK)),environments/$(STACK),$(STACK))
TF    := terraform -chdir=$(DIR)
BACKEND := $(if $(wildcard $(DIR)/backend.hcl),-backend-config=backend.hcl)
VARS    := $(if $(wildcard $(DIR)/$(STACK).tfvars),-var-file=$(STACK).tfvars)

.PHONY: init plan apply output fmt validate check show
check:
	@test -n "$(STACK)" || { echo "set STACK=bootstrap|dns|artifacts|audit|dev|prod"; exit 1; }
	@test -d "$(DIR)" || { echo "unknown stack: $(STACK)"; exit 1; }
	@aws sts get-caller-identity --query Account --output text

init: check
	$(TF) init $(BACKEND)

validate: check
	$(TF) validate

plan: check
	$(TF) plan $(VARS) -out=$(STACK).tfplan

show: check
	$(TF) show $(STACK).tfplan

apply: check
	@test -f "$(DIR)/$(STACK).tfplan" || { echo "run 'make plan STACK=$(STACK)' first"; exit 1; }
	$(TF) apply $(STACK).tfplan
	@rm -f $(DIR)/$(STACK).tfplan

output: check
	$(TF) output

fmt:
	terraform -chdir=. fmt -recursive
