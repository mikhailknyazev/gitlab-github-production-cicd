# Read, release and apply a plan

This page shows what to look at in a plan before you release it, and what to do when the plan gate or apply refuses it, or when another job ends red. It applies to GitLab and GitHub.

## Read the plan

The plan gate, a script that checks each plan, stops the changes that would cost you the most ([its rules](../reference/quality-gate.md)). It cannot know whether a change is the one that you want. That is your part. So go through the log of the plan job in this order. (On GitHub, the summary of the run also shows the gate's report and the checksum, but not the changes themselves.)

1. **The line with the checksum.** Near its end, the log of a good plan says `Plan saved for <cluster> in the state bucket`, followed by the SHA-256 checksum. Without this line there is no plan to release, even if the log shows a count such as `Plan: 3 to add`.
2. **The place.** The project, the AWS account, the Region and the cluster must be the ones that you mean. You find the expected account in the name (ARN) of the pipeline's AWS role: on GitLab in the pipeline file, on GitHub in the repository's variables. The Region stands beside it.
3. **Everything that goes away.** Search for `will be destroyed` and `must be replaced`, and find the reason for each of them.
4. **Every other change.** Each one must come from the merge request that you are releasing. If one does not, an earlier merge never got its apply, or somebody has changed the cluster by hand. Find out which, before anybody releases the plan.

**A plan can look larger than it is.** Terraform learns some values only during the apply. Even a new tag then shows the trust policies of the operator roles as changed, with the note `known after apply`. Release the plan only if you can explain each change in it, this one too. Tell your team about this note, so that nobody stops reading long plans.

**A plan can also show too little.** It says `No changes` although somebody has upgraded the cluster outside Terraform, because the provider compares only the version that you asked for. So look at the version in Red Hat's console from time to time.

## Release it

Apply runs only the plan whose checksum you enter, and only if this plan was made from the newest commit on `main`:

- **Copy the checksum from the log of the plan job.** A script that takes it from S3, beside the plan file, compares the file with itself. If somebody has replaced the file there, the checksum fits just as well.
- **Start apply with it.** On GitLab, apply waits in the pipeline of the plan: open the job `apply` and type the checksum into the input `plan_sha256`. On GitHub, apply is a workflow of its own: open *Actions*, choose the workflow `apply`, and press *Run workflow*. Keep the branch `main`, choose the same cluster, and type the checksum into `plan_sha256`.
- **Type no password and no token there.** On GitLab, for example, everyone who may see the project's jobs can also read a job's inputs.
- **Merge nothing until apply has begun its change,** because apply accepts only a plan from the newest commit.

## Save who has released it

An auditor may ask months later who released a change. By then, a log can be erased, or a person can have another name. So save the record soon after the apply. On GitLab, with the function `gitlab` and the variable `project` from [`first-setup.md`](../setup/first-setup.md#1-set-the-names-once):

```bash
# Purpose: save who has released the changes of one pipeline, each attempt that has started with its log. It changes nothing in GitLab.
# Common failure: a pipeline with more than 100 jobs, retries counted. Read page=2 as well, and so on.
(
  set -euo pipefail
  umask 077
  pipeline="<the number in the pipeline's address>"
  record="release-$pipeline"
  mkdir "$record"
  gitlab "$project/pipelines/$pipeline/jobs?include_retried=true&per_page=100" |
    jq '[.[] | select((.name | IN("plan", "apply", "destroy")) and .started_at != null)] | sort_by(.id)' >"$record/jobs.json"
  while read -r id; do
    gitlab "$project/jobs/$id/trace" >"$record/$id.log"
    checksum="$(sed -nE 's/^.*(SHA-256: |with the checksum )([0-9a-f]{64}).*$/\2/p' "$record/$id.log" | sort -u)"
    jq -r --argjson id "$id" --arg checksum "${checksum:-no checksum}" '.[] | select(.id == $id) |
      [.id, .name, .status, .user.username, .user.id, .started_at, .commit.short_id, $checksum] | @tsv' "$record/jobs.json"
  done < <(jq '.[].id' "$record/jobs.json") | tee "$record/attempts.txt"
)
```

Each line of the answer is one attempt: the job's number, its name and result, the person's name and number, the start, the commit and the checksum. Copy the folder to a place that the project's members cannot change.

- **The person stands at the job `apply`.** The pipeline itself names the person who started it, and the merge request the one who merged the change. These can be three people.
- **A retry is an attempt of its own,** perhaps by somebody else. GitLab's page of the pipeline shows the last attempt, and this list shows all of them.
- **Two people or one?** Compare the person at `apply` with the author of the merge request. In GitLab Community Edition, a Maintainer can also release their own change. The records show it afterwards, but nothing prevents it.

On GitHub, the run of the workflow `apply` names the person who has started it. If somebody repeats the run, it names this person too, but the run keeps the rights of the first one, so save both names. Download the log there, because GitHub deletes it after 90 days by default, and after [400 days](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository#configuring-the-retention-period-for-checks-workflow-runs-commit-statuses-artifacts-and-logs-in-your-repository) at the latest.

## When apply refuses the plan

Apply stops in these cases before it changes anything in the cluster. The job's log names the reason. If it shows none of these lines, look first at the steps before the apply: the guard and the sign-in to AWS.

| The log says | What has happened | What to do |
|---|---|---|
| `this run holds a commit that is no longer the newest` | `main` has a newer commit, normally because somebody has merged since the plan | start a new pipeline or a new plan run, and read its plan |
| `this plan was made from another commit` | the checksum belongs to the plan of another commit | copy the checksum of the plan for the newest commit, or make a new plan |
| `the state bucket holds no plan with this checksum` | the checksum has a mistake or belongs to another cluster, the plan is used or deleted, or the job could not read the bucket | copy the checksum again and read the error of S3 above this line. On GitLab, use *Retry job with modified values*, because a plain *Retry* keeps the old checksum. If the new job still uses the old one, or the plan is gone, start a new pipeline and read its plan |
| `the saved plan does not say which commit it was made from` | the small file beside the plan, `commit.txt`, could not be read | read the error of S3 above this line; if the file is gone, make a new plan |
| `this plan is ... minutes old` | a plan is valid for eight hours unless you have set another time, and the released job may have waited for a free runner | make a new plan |
| `the saved plan is not the one that was reviewed` | the file in the bucket is another one than the log names | do not try again; find out who can write to the state bucket |
| `Saved plan is stale` | another run has changed the state since the plan | make a new plan |
| `this runner's clock is more than five minutes behind` | the script cannot tell how old the plan is | correct the clock of the runner's machine, then start the job again |
| `AWS did not report the calling account` or `AWS did not return a complete session` | the sign-in to AWS gave no usable answer | start the job again; if the line comes back, compare the role's trust with [what the token says](../setup/forge-settings.md#see-what-a-jobs-token-says) |

If your plans should wait for less than eight hours, set your own limit. For two hours, set `PLAN_VALID_MINUTES=120` in the pipeline file, where the apply job sets `PLAN_SHA256`. The script counts from the time at which AWS stored the plan.

If apply fails after it has begun, first make sure that no job and no command in a terminal is still working on the cluster. Then compare Terraform's state with what Red Hat and AWS show. After a failed create, there are two cases: if the state holds the new cluster, follow ["Recover a partial create"](../../README-example.md#recover-a-partial-create). If it does not, Red Hat may still be creating the cluster, so follow ["A create that was cut off"](removing-a-cluster.md#a-create-that-was-cut-off). Make a new plan only when the state agrees with Red Hat and AWS.

## When another job ends red

The first error in the log tells you more than the last line. For each job, this table says whether anything has changed in the cluster, and what to do next:

| The job | What has happened | What to do |
|---|---|---|
| Any job, right at its start | It waits for a runner, one of the first checks refuses it, or its sign-in to AWS fails. This job has changed nothing. | Correct the setting that the message names. Starting the job again does not help before. For the sign-in, compare the role's trust with [what the token says](../setup/forge-settings.md#see-what-a-jobs-token-says). If there is no log at all, look for a runner that is online, takes this job's tag and branch, and has time for it. |
| `plan` | Lines that begin with `Refused:` name a change that the plan gate does not allow. Without them, the first error comes from Terraform or a sign-in. In both cases, nothing has changed, and there is no new plan to release. | Correct the setting in Git, merge, and make a new plan. If the control plane and the workers should both get a new version, [the control plane goes first](day2-and-production.md#a-new-openshift-version). |
| `apply`, after `Applied the reviewed plan` | Terraform's change is made. Only the step for a temporary administrator has failed, on a cluster without a password. | Follow [the sign-in guide](../setup/sign-in-without-a-password.md#when-something-goes-wrong). |
| `bootstrap` | The cluster is there, but the job could not reach it, could not read your Git repository, or has waited too long for an Operator or for Argo CD. | After a repair outside Git, for example of the network or a credential, start this job again: *Retry* on GitLab, *Re-run failed jobs* on GitHub. It works with the old commit. So if the repair is a commit to the files that bootstrap uses, start a new pipeline and release its plan. If the message says that the temporary administrator has expired, follow [the sign-in guide](../setup/sign-in-without-a-password.md#when-something-goes-wrong). |
| `verify` | Each line that begins with `WRONG` names a check that has failed. Without such a line, the job could not sign in to the cluster or got no answer from it. The job itself changes nothing. | After a change of the workers or an upgrade, wait some minutes and start the job again. Otherwise, repair what the line or the first error names, and then start it again. |
| `destroy` | Something is left, or the job has stopped before it deleted anything. | Go on with [this section](removing-a-cluster.md#when-the-destroy-job-ends-red). It says when you may start destroy again, and when you only repeat the check. |

## Keep the tools of plan and apply equal

Another version of Terraform or of a provider can refuse a saved plan. So this example pins them all, and plan and apply use the same ones. After an upgrade of one of them, make a new plan and read it again. For a new version of the RHCS provider, also compare the plan gate's list of fixed settings with the provider's documentation ([how](../reference/quality-gate.md#what-each-step-checks)).
