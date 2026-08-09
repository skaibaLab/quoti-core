# Quoti Contributor Code of Conduct

## Why this document exists

The code in this repository holds ether that belongs to other people. This fact shapes everything
below.

In most projects, bad behaviour costs goodwill. Here it can cost user funds. Think about a reviewer
who stops raising objections because someone was rude the last time. Or a change that ships because
nobody felt safe to question it. Or a researcher who gets frustrated and posts a flaw in public.
Each of these starts as a social problem. Each one can end in lost money.

We treat conduct as part of the safety of the protocol. It is not manners added on the side.

This document applies to everyone here. That includes maintainers, new contributors, auditors, and
security researchers.

## How we work on the code

**Use evidence.** Support each claim about the protocol with something a reader can check. A test, a
trace, a transaction, or a line number all work. "This is fine" is not a review. "This is fine
because the call reverts when `_amount` is more than the buffer, see line 412" is a review.

**Review the change, not the person.** Direct technical criticism is welcome, and the code is better
for it. Criticism of the author instead of the work is not welcome.

**Say when you are not sure.** "I do not understand this well enough to approve it" is a useful
answer. It is always acceptable. Nobody is expected to have read every contract.

**Anyone can raise a safety concern.** We judge a concern about correctness or user funds on its
merits. The experience of the person who raised it does not change that. New contributors often see
problems that other people have stopped noticing.

**Do not create false urgency.** Do not push a reviewer to approve a change to fund handling because
of a deadline, a launch, or market conditions. That pressure is itself a conduct problem. If
something is genuinely urgent, say so and explain why.

**Report your own mistakes.** A bug that you introduce and report quickly is worth more to this
project than a bug that you defend. We do not punish people for reporting their own errors.

## Handling security issues

We apply the strictest rules here, because the damage is permanent.

- Report a possible vulnerability in private. Follow [SECURITY.md](/SECURITY.md). Do not use a
  public issue, a pull request, a commit message, or a social media post. Do not hint at the problem
  in public either. A hint is often enough for someone to find the flaw.
- Do not publish a working exploit or an attack script for an unfixed issue on a live deployment.
  This includes a fork, a gist, and a writeup.
- Do not test against a live deployment. Use a local fork or a testnet. Never probe production
  contracts that hold user funds.
- Do not use a disclosure as leverage. Do not demand payment. Do not threaten to publish. Do not set
  a deadline as a condition of telling us about a flaw.
- Keep to an embargo after you agree to one. We will keep to the timeline that we commit to.

Researchers who act in good faith are welcome. We will credit you if you want that. We will not
threaten legal action over work that stays inside these limits.

## Money, markets, and influence

A protocol with a token attracts people who have no interest in the engineering. Keep that activity
out of this repository.

- Do not discuss price, trading, or promotion in issues, pull requests, or reviews. Other places
  exist for that.
- Declare a financial interest when you argue for a change that would benefit a position you hold.
  To have an interest is normal and acceptable. To hide it while you argue on technical merit is
  not.
- Do not impersonate a maintainer or a contributor. A maintainer will never ask you for a private
  key, a seed phrase, a wallet signature, or a deployment credential. Any message that asks for
  these is fraud, whatever name is on it. Please report it.
- Do not farm contributions. Trivial or automated pull requests that only build a contribution
  record waste review time that this code needs elsewhere.

## Treating people decently

Everything above depends on people who are willing to speak up. So this part is not negotiable.

Harassment and discrimination have no place here, in public or in private. This covers behaviour
that targets a person for their age, disability, ethnicity or race, gender identity or expression,
nationality, appearance, religion, sex characteristics, or sexual orientation. It also covers
behaviour that targets a person for their level of experience, education, or background. Contempt
for people who are still learning damages the review culture that this project needs.

We do not accept:

- sexual language or images, or unwanted sexual attention of any kind
- insults, demeaning remarks, or repeated disruption of technical discussion
- publication of private information, such as a legal name, an address, an employer, or a wallet
  identity, without clear consent
- pressure or threats that push a person to leave the project
- help or encouragement for any of the above

## Where this applies

This Code of Conduct covers all project spaces. That includes the repository, issues, pull requests,
reviews, discussions, and any official Quoti channel.

It also applies when a person represents Quoti in public. Examples are a talk at an event, a post
from an official account, and work as an appointed representative.

We can also consider behaviour outside these spaces when it affects the safety of people inside
them.

## Reporting a concern

Send an email to [info@quoti.org](mailto:info@quoti.org). Tell us what happened, where it happened,
and roughly when. Add links if you have them. A partial report is better than no report. You do not
need to prove your case before you raise it.

If your concern involves a maintainer, say so in the message. Someone who is not the subject of the
report will handle it.

We keep the identity of a reporter confidential. We will not give it to the reported person, and we
will not publish it. The only exception is when the reporter agrees to it.

To report a security vulnerability instead of a conduct problem, use [SECURITY.md](/SECURITY.md).

## How we respond

We review every report. We aim to confirm that we received it quickly. We tell the reporter the
outcome after we make a decision.

Our response matches the harm caused. It also depends on whether the behaviour continues after we
raise it. A response can be any of the following:

- a private explanation of what went wrong
- a public correction
- an edit or a revert of the work involved
- a temporary suspension from project spaces
- a permanent ban

When there is a security or access risk, we can also remove repository or infrastructure access
immediately while we investigate.

A first mistake that stands alone normally leads to a conversation, not a sanction. Deliberate harm,
retaliation against a reporter, or repeated behaviour after a request to stop moves quickly to a
ban.

We explain our decisions to the people involved. The one exception is when an explanation would
expose a reporter or an unfixed vulnerability.

## Maintainer responsibilities

Maintainers must apply this document consistently, including to themselves. They can edit, remove,
or reject work that conflicts with it. They must say why when they do.

This Code of Conduct applies to maintainers on the same terms as everyone else. We expect more of
them, because they know the project best.
