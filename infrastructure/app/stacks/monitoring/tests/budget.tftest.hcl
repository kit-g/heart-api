# Tests for the monitoring stack.
#
# Run from this module's directory:  terraform init && terraform test
#
# Plan-only, no credentials: everything asserted here is decided locally, from
# the alarm map and the dashboard's rendered JSON.

provider "aws" {
  region                      = "ca-central-1"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
}

variables {
  name_prefix           = "heart-api"
  region                = "ca-central-1"
  function_name         = "heart-api"
  api_gateway_name      = "heart-api"
  events_queue_name     = "heart-api-events"
  events_dlq_name       = "heart-api-events-dlq"
  web_distribution_id   = "E1WEB"
  media_distribution_id = "E1MEDIA"
  log_group_name        = "/aws/lambda/heart-api"
  concurrency_limit     = 12
}

run "alarms_stay_inside_the_free_tier" {
  command = plan

  variables {
    alarm_topic_arn = "arn:aws:sns:ca-central-1:000000000000:monitoring"
  }

  # The CloudWatch always-free tier is ten alarm metrics per account. Every
  # alarm here watches exactly one metric, so the resource count is the spend.
  # This is a budget, not a limit imposed by anything AWS will refuse — going
  # over starts a bill instead of an error, which is why it is asserted.
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.this) <= 10
    error_message = "More than ten alarms: the eleventh leaves the free tier. Retire one or accept the cost deliberately."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.this) > 0
    error_message = "A topic was supplied but no alarm was planned"
  }

  # Every alarm must actually notify. An alarm with no action is a coloured
  # square on a page nobody has open.
  assert {
    condition = alltrue([
      for alarm in values(aws_cloudwatch_metric_alarm.this) :
      contains(alarm.alarm_actions, var.alarm_topic_arn)
    ])
    error_message = "Every alarm must notify the topic"
  }

  # Absent data is the normal state for all of these: no errors, no throttles,
  # an empty DLQ. Anything else here would alarm on quiet.
  assert {
    condition = alltrue([
      for alarm in values(aws_cloudwatch_metric_alarm.this) :
      alarm.treat_missing_data == "notBreaching"
    ])
    error_message = "Missing data must not read as breaching"
  }
}

run "the_concurrency_alarm_needs_the_ceiling_in_every_minute_of_five" {
  command = plan

  variables {
    alarm_topic_arn = "arn:aws:sns:ca-central-1:000000000000:monitoring"
  }

  # A moment at the ceiling is a burst the reservation absorbs; five minutes
  # of every minute at it is the news.
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.this["lambda_at_concurrency_limit"].threshold == 12 &&
      aws_cloudwatch_metric_alarm.this["lambda_at_concurrency_limit"].period == 60 &&
      aws_cloudwatch_metric_alarm.this["lambda_at_concurrency_limit"].evaluation_periods == 5 &&
      aws_cloudwatch_metric_alarm.this["lambda_at_concurrency_limit"].datapoints_to_alarm == 5 &&
      aws_cloudwatch_metric_alarm.this["lambda_at_concurrency_limit"].statistic == "Maximum"
    )
    error_message = "The concurrency alarm should fire only when every one of five minutes reaches the function's limit"
  }
}

run "a_function_without_a_ceiling_gets_no_concurrency_alarm" {
  command = plan

  variables {
    alarm_topic_arn   = "arn:aws:sns:ca-central-1:000000000000:monitoring"
    concurrency_limit = null
  }

  assert {
    condition     = !contains(keys(aws_cloudwatch_metric_alarm.this), "lambda_at_concurrency_limit")
    error_message = "Without a reserved ceiling there is no limit of its own to alarm on"
  }
}

run "an_empty_topic_opts_the_environment_out" {
  command = plan

  variables {
    alarm_topic_arn = ""
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.this) == 0
    error_message = "An empty topic ARN must plan no alarms"
  }

  # The dashboard is not part of the opt-out: it costs nothing and dev wants it.
  assert {
    condition     = aws_cloudwatch_dashboard.this.dashboard_name == "heart-api-overview"
    error_message = "The dashboard should be built regardless of alarms"
  }
}
