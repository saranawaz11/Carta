.PHONY: install inventory check dev prod deploy-dev deploy-prod

export ANSIBLE_ROLES_PATH := $(CURDIR)/roles

install:
	python3 -m pip install -r requirements.txt
	ansible-galaxy collection install -r requirements.yml

inventory:
	ansible-inventory -i inventory/aws_ec2.yml --graph

check:
	ANSIBLE_ROLES_PATH=$(ANSIBLE_ROLES_PATH) ansible-playbook -i localhost, playbooks/site.yml --syntax-check
	ansible-playbook -i localhost, playbooks/deploy.yml --syntax-check

dev:
	ansible-playbook -i inventory/aws_ec2.yml playbooks/site.yml --limit dev

prod:
	ansible-playbook -i inventory/aws_ec2.yml playbooks/site.yml --limit prod

deploy-dev:
	@test -n "$(KEY)" || { echo "set KEY=releases/dev/<version>.json"; exit 1; }
	@test -n "$(VERSION_ID)" || { echo "set VERSION_ID=<S3-VersionId>"; exit 1; }
	ansible-playbook -i inventory/aws_ec2.yml playbooks/deploy.yml --limit dev -e release_key="$(KEY)" -e release_version_id="$(VERSION_ID)"

deploy-prod:
	@test -n "$(KEY)" || { echo "set KEY=releases/prod/<version>.json"; exit 1; }
	@test -n "$(VERSION_ID)" || { echo "set VERSION_ID=<S3-VersionId>"; exit 1; }
	ansible-playbook -i inventory/aws_ec2.yml playbooks/deploy.yml --limit prod -e release_key="$(KEY)" -e release_version_id="$(VERSION_ID)"
