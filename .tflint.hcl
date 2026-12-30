# Purpose: TFLint's own Terraform rules, all of them, as part of the quality gate.
# Common failure: linting with the default preset only, or failing on errors alone. Here every rule
# of the bundled Terraform ruleset runs, and any finding fails, a notice as much as an error.
plugin "terraform" {
  enabled = true
  preset  = "all"
}

# The five folders are root configurations, not modules for reuse: each keeps its few inputs and
# outputs beside the resources they serve, which this rule would move into separate files.
rule "terraform_standard_module_structure" {
  enabled = false
}
