data "aws_region" "current" {}

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
}

module "content" {
  source           = "../../stacks/content"
  region           = local.region
  account_id       = local.account_id
  supabase_project = { name = "Heart dev" }
}

module "firebase" {
  source         = "../../stacks/firebase"
  name_prefix    = "${var.name_prefix}-firebase"
  runtime        = var.python_runtime
  handler        = var.lambda_handler
  log_retention  = var.log_retention
  events_enabled = var.events_enabled
}

module "api" {
  source                       = "../../stacks/api"
  environment                  = "dev"
  region                       = local.region
  account_id                   = local.account_id
  name_prefix                  = "${var.name_prefix}-api"
  log_retention                = var.log_retention
  firebase_project_id          = var.firebase_project_id
  firebase_events_queue        = module.firebase.events_queue
  content_bucket               = module.content.content_bucket
  database                     = module.content.database
  apple_sign_in                = local.apple_sign_in
  message_tag_keys             = local.message_tag_keys
  report_review_key            = local.report_review_key
  account_deletion_offset_days = 2
  # 1.13 is the first store release (CLAUDE.md, Compatibility floor). Enforcement
  # waits until 1.13 is in both stores: 1.9.0 builds were still in the field on
  # 2026-10-11 (Sentry), and the 426 would send them to an update that isn't there.
  minimal_app_version = "1.13.0"
  enforce_app_version = false
  monitoring_email    = "info@heart-of.me"
  media_distribution  = local.media_host
  events_enabled      = var.events_enabled
  # Dev builds all read the custom domain; nothing calls execute-api.
  close_execute_api = true
  custom_domain = {
    name            = local.api_host
    certificate_arn = module.api_certificate.arn
  }
  mcp_domain = {
    name            = local.mcp_host
    certificate_arn = module.mcp_certificate.arn
  }
  allowed_origins = local.browser_origins
  site_origin     = "https://dev.heart-of.me"
}

locals {
  # Everything the web build talks to has to name the same set: the API for its
  # own calls, the media distribution for the exercise library and images. A
  # browser refused by either is equally stuck, so they are one list.
  #
  # 7357 is the web port the app's local run configuration pins. That config is
  # not checked in, so nothing here can derive the number or notice it changing
  # — if a local browser starts being refused, this is the line to look at.
  # `localhost` and `127.0.0.1` are separate origins to a browser, hence both.
  browser_origins = [
    "https://dev.heart-of.me",
    "https://www.dev.heart-of.me",
    "http://localhost:7357",
    "http://127.0.0.1:7357",
  ]
}

module "assets" {
  source           = "../../stacks/assets"
  name_prefix      = "${var.name_prefix}-assets"
  runtime          = "python3.12" # Pillow wheels don't run on Lambda > 3.12
  handler          = var.lambda_handler
  log_retention    = 7
  content_bucket   = module.content.content_bucket
  api_events_queue = module.api.events_queue
  events_enabled   = var.events_enabled
}

module "cdn" {
  source                             = "../../stacks/cdn"
  media_distribution_ssl_certificate = module.media_certificate.arn
  media_distribution_aliases         = [local.media_host]
  media_cors_origins                 = local.browser_origins
  web_distribution_ssl_certificate   = module.web_certificate.arn
  web_distribution_aliases           = [local.web_host, local.www_host]
  firebase_auth_domain               = "heart-of-yours-dev.firebaseapp.com"
  content_bucket                     = module.content.content_bucket
  static_bucket                      = module.content.static_bucket
}

module "monitoring" {
  source                = "../../stacks/monitoring"
  name_prefix           = "${var.name_prefix}-api"
  region                = local.region
  function_name         = module.api.function_name
  api_gateway_name      = module.api.api_gateway_name
  events_queue_name     = module.api.events_queue_name
  events_dlq_name       = module.api.events_dlq_name
  web_distribution_id   = module.cdn.web_distribution.id
  media_distribution_id = module.cdn.media_distribution.id
  log_group_name        = module.api.log_group_name
  # the function's own ceiling; with none reserved, the account's quota of 10
  concurrency_limit = coalesce(module.api.api_concurrency, 10)
  # No alarms in dev: the topic's subscriber is a human inbox, and dev is where
  # things are meant to break. Same opt-out as the deploy workflow's empty
  # MONITORING_TOPIC_ARN.
  alarm_topic_arn = ""
}

# Sign in with Apple. Only the key itself is a secret: the team, key and client
# ids are identifiers, and already sit in plaintext beside the provisioning
# profiles under the same prefix.
#
# Its own key, not prod's — a key is configured against a primary App ID, and
# prod's does not cover `me.heart-of.ios.dev`.
data "aws_s3_object" "apple_sign_in_key" {
  bucket = module.content.static_bucket.bucket
  key    = "secrets/appstore/AuthKey_${local.apple_key_id}.p8"

  # Terraform only populates `body` for content types it treats as text, and
  # `aws s3 cp` types a .p8 as application/pkcs8 — so this object is stored as
  # text/plain, unlike the App Store Connect key beside it. That is a hack, and
  # the failure it invites is silent: an empty body ships a blank
  # APPLE_PRIVATE_KEY, AppConfig reads the set as incomplete, and revocation
  # stops while deletions carry on. Caught here instead, at plan time.
  lifecycle {
    postcondition {
      condition     = can(regex("BEGIN PRIVATE KEY", self.body))
      error_message = "secrets/appstore/AuthKey_${local.apple_key_id}.p8 read back empty or unparseable - re-upload it with --content-type text/plain."
    }
  }
}

locals {
  # The filename carries it, so rotating the key is one edit here.
  apple_key_id = "B36L4GLHJD"

  apple_sign_in = {
    team_id     = "DFX2JYT8BM"
    key_id      = local.apple_key_id
    private_key = data.aws_s3_object.apple_sign_in_key.body
    client_ids  = ["me.heart-of.ios.dev"]
  }
}

# Coaching's keys (docs/2026-11-01.coaching.md, Encryption). Each is optional:
# until its object is uploaded the variable stays empty and that feature stays
# off, so a plan never fails on a key nobody has generated yet. Both objects are
# stored as text/plain, or `body` reads back empty (see the Apple key above).
# `scripts/coaching_keys.py <env>` makes and uploads both, and rotates the first.
#
# message-tag-keys.txt: the HMAC keys that tag messages, `id:base64` pairs,
# comma-separated, newest first; rotating adds a pair at the front.
# report-review-key.txt: the public half of the pair reports are sealed to. Its
# private half is under secrets/review/, which nothing here reads.
data "aws_s3_objects" "coaching_keys" {
  bucket = module.content.static_bucket.bucket
  prefix = "secrets/coaching/"
}

data "aws_s3_object" "message_tag_keys" {
  count  = contains(data.aws_s3_objects.coaching_keys.keys, "secrets/coaching/message-tag-keys.txt") ? 1 : 0
  bucket = module.content.static_bucket.bucket
  key    = "secrets/coaching/message-tag-keys.txt"
}

data "aws_s3_object" "report_review_key" {
  count  = contains(data.aws_s3_objects.coaching_keys.keys, "secrets/coaching/report-review-key.txt") ? 1 : 0
  bucket = module.content.static_bucket.bucket
  key    = "secrets/coaching/report-review-key.txt"
}

locals {
  message_tag_keys  = trimspace(try(data.aws_s3_object.message_tag_keys[0].body, ""))
  report_review_key = trimspace(try(data.aws_s3_object.report_review_key[0].body, ""))
}
