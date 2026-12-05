variable "aws_region" {
  description = "AWS region that holds the existing VPC and subnet."
  type        = string

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.aws_region))
    error_message = "aws_region must be a region name such as ap-south-1."
  }
}

variable "deployment_name" {
  description = "Short name used for resource names and the SSM parameter path."
  type        = string
  default     = "carta"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,31}$", var.deployment_name))
    error_message = "deployment_name must be 1-32 lowercase letters, digits, or hyphens, starting with a letter."
  }
}

variable "vpc_id" {
  description = "Existing VPC. Terraform never creates or deletes networking."
  type        = string

  validation {
    condition     = can(regex("^vpc-[0-9a-f]+$", var.vpc_id))
    error_message = "vpc_id must look like vpc-0123456789abcdef0."
  }
}

variable "subnet_id" {
  description = "Existing public subnet in vpc_id with a default route to an internet gateway."
  type        = string

  validation {
    condition     = can(regex("^subnet-[0-9a-f]+$", var.subnet_id))
    error_message = "subnet_id must look like subnet-0123456789abcdef0."
  }
}

variable "key_pair_name" {
  description = "Existing EC2 key pair for SSH access."
  type        = string

  validation {
    condition     = can(regex("^[-A-Za-z0-9._/]{1,255}$", var.key_pair_name))
    error_message = "key_pair_name contains unsupported characters."
  }
}

variable "authorized_ssh_cidr" {
  description = "Operator IPv4 address as a single /32 CIDR allowed to use SSH."
  type        = string

  validation {
    condition = (
      can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/32$", var.authorized_ssh_cidr)) &&
      can(cidrhost(var.authorized_ssh_cidr, 0)) &&
      var.authorized_ssh_cidr != "0.0.0.0/32"
    )
    error_message = "authorized_ssh_cidr must be one specific IPv4 address ending in /32."
  }
}

variable "instance_type" {
  description = "x86_64 EC2 instance type. t3.medium has enough memory for on-server Docker builds."
  type        = string
  default     = "t3.medium"

  validation {
    condition     = can(regex("^[a-z0-9]+\\.[a-z0-9]+$", var.instance_type))
    error_message = "instance_type must look like t3.medium."
  }
}

variable "root_volume_size_gb" {
  description = "Encrypted root volume size in GiB; Docker image builds need more than the AMI default."
  type        = number
  default     = 30

  validation {
    condition     = var.root_volume_size_gb >= 20 && var.root_volume_size_gb <= 500
    error_message = "root_volume_size_gb must be between 20 and 500."
  }
}

variable "github_repository" {
  description = "Public GitHub repository in owner/name form."
  type        = string
  default     = "saranawaz11/Carta"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must use owner/repository format."
  }
}

variable "git_ref" {
  description = "Branch or tag of the public repository to deploy. The server reports the commit it resolves to."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$", var.git_ref)) && !strcontains(var.git_ref, "..")
    error_message = "git_ref must be a branch or tag name using letters, digits, '.', '_', '-', or '/'."
  }
}

variable "clerk_publishable_key" {
  description = "Clerk publishable key (NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY). Not a secret."
  type        = string

  validation {
    condition     = can(regex("^pk_(test|live)_[A-Za-z0-9=$_-]+$", var.clerk_publishable_key))
    error_message = "clerk_publishable_key must start with pk_test_ or pk_live_."
  }
}

variable "clerk_issuer" {
  description = "Clerk issuer URL (CLERK_ISSUER)."
  type        = string

  validation {
    condition     = can(regex("^https://[A-Za-z0-9.-]+$", var.clerk_issuer))
    error_message = "clerk_issuer must be an https:// origin without a path."
  }
}

variable "clerk_sign_in_url" {
  description = "Clerk sign-in route (NEXT_PUBLIC_CLERK_SIGN_IN_URL)."
  type        = string
  default     = "/sign-in"
}

variable "clerk_sign_up_url" {
  description = "Clerk sign-up route (NEXT_PUBLIC_CLERK_SIGN_UP_URL)."
  type        = string
  default     = "/sign-up"
}

variable "openai_chat_model" {
  description = "OPENAI_CHAT_MODEL."
  type        = string
  default     = "gpt-4o-mini"
}

variable "openai_embedding_model" {
  description = "OPENAI_EMBEDDING_MODEL."
  type        = string
  default     = "text-embedding-3-small"
}

variable "openai_transcribe_model" {
  description = "OPENAI_TRANSCRIBE_MODEL."
  type        = string
  default     = "gpt-4o-transcribe"
}

variable "voice_vad_threshold" {
  description = "VOICE_VAD_THRESHOLD."
  type        = number
  default     = 0.4
}

variable "voice_silence_ms" {
  description = "VOICE_SILENCE_MS."
  type        = number
  default     = 1000
}

variable "secret_version" {
  description = "Non-secret counter. Increase it to rewrite the SSM secret parameters after rotating a secret value."
  type        = number
  default     = 1
}

variable "database_url" {
  description = "Existing Neon PostgreSQL URL (DATABASE_URL). Supply with TF_VAR_database_url."
  type        = string
  sensitive   = true
  ephemeral   = true

  validation {
    condition     = can(regex("^postgres(ql)?(\\+[a-z0-9]+)?://", var.database_url)) && !can(regex("[\\r\\n]", var.database_url))
    error_message = "database_url must be a single-line postgresql:// URL."
  }
}

variable "clerk_secret_key" {
  description = "Clerk secret key (CLERK_SECRET_KEY). Supply with TF_VAR_clerk_secret_key."
  type        = string
  sensitive   = true
  ephemeral   = true

  validation {
    condition     = can(regex("^sk_(test|live)_[A-Za-z0-9]+$", var.clerk_secret_key))
    error_message = "clerk_secret_key must start with sk_test_ or sk_live_."
  }
}

variable "openai_api_key" {
  description = "OpenAI API key (OPENAI_API_KEY). Supply with TF_VAR_openai_api_key."
  type        = string
  sensitive   = true
  ephemeral   = true

  validation {
    condition     = length(var.openai_api_key) > 0 && !can(regex("[\\s]", var.openai_api_key))
    error_message = "openai_api_key must be a non-empty value without whitespace."
  }
}
