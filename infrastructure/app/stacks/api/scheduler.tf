resource "aws_iam_role" "scheduler" {
  name               = "${var.name_prefix}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume_role.json
}

data "aws_iam_policy_document" "scheduler_assume_role" {
  statement {
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role_policy" "scheduler_sqs_send" {
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler_sqs_send.json
}

data "aws_iam_policy_document" "scheduler_sqs_send" {
  statement {
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.events.arn]
  }
}

resource "aws_sns_topic_subscription" "monitoring_email" {
  count     = var.monitoring_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.monitoring.arn
  protocol  = "email"
  endpoint  = var.monitoring_email
}

# The hourly job behind daily pushes. A person's evening depends on where they
# are, so every hour is someone's. It reaches Firebase, which pg_cron can't.
resource "aws_scheduler_schedule" "push_digest" {
  name = "${var.name_prefix}-push-digest"

  flexible_time_window {
    mode = "OFF"
  }

  schedule_expression = "rate(1 hour)"

  target {
    arn      = aws_sqs_queue.events.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ type = "push.digest" })
  }
}

# The daily look for accounts whose deletion date has passed and that are
# still here. A scheduled deletion is one event, dropped after three failed
# deliveries, and nothing else comes back for it. It deletes from S3 and
# revokes at Apple, which pg_cron can't.
resource "aws_scheduler_schedule" "account_sweep" {
  name = "${var.name_prefix}-account-sweep"

  flexible_time_window {
    mode = "OFF"
  }

  schedule_expression = "rate(1 day)"

  target {
    arn      = aws_sqs_queue.events.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ type = "account.sweep" })
  }
}
