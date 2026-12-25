# 0020: Apple Intelligence in the query editor and filters

**Status:** accepted (December 2026)

## Context

People who don't write SQL every day know what they want to see, but not how to ask for it. The
on-device `SystemLanguageModel` can write SQL privately and offline, and
[Ask About Database](0018-app-intents.md) already used it. It's a small model: its context is 8,192
tokens, it can't reason in steps, and its mistakes often look right.

We measured it on 60 questions about four databases: a bookshop, a clinic, a gym and a Core Data
store. A script compared the rows each statement returned with those of a reference statement. The
comparison is lenient, so read the scores as approximate.

| Approach | Right |
|---|---|
| Free-form SQL, with the schema in the prompt | 8 of the first 15 questions |
| A form with the database's columns, compiled to SQL | 14 of 25; the model filled in parts nobody asked for |
| Several answers, keeping the one whose rows agree | No better: wrong answers agree with each other |
| Checked SQL, with examples about another database | 23 of 35 |
| Checked SQL, with examples made from the open database | 52 of 60, with 5 wrong and 3 left without an answer |

An answer takes 1 to 3 seconds, and up to about 7 with retries. On filters, the final version
turned 21 of 30 phrases into exactly the filters and sort we expected.

## Decision

### Describe a query

A new query has a "Describe the rows you want" field above its SQL. In other queries, the Apple
Intelligence menu opens it. The SQL goes in the editor as one edit that Undo reverts. It doesn't
run by itself, because it can be wrong and the person should see it first. When the editor already
has a statement, the description changes that statement.

`QueryWriter` does the work, for the editor and for Ask About Database:

- `SchemaPrompt` describes the tables that the request is most likely about, up to half of the
  model's context: columns, types, links and a few values. It leaves out views that the request
  doesn't name, because they repeat what tables hold and mislead the model.
- `QueryExamples` writes questions and answers from the database's own tables, values and foreign
  keys, so the model copies correct names, joins and date conversions. This helped more than
  anything else.
- Names that need quoting are in brackets in the prompt. The model answers in JSON, and it
  breaks an answer that has to escape double quotes.
- SQLite prepares each statement, which catches invented names and anything that writes.
  `JoinCheck` then compares joins with the foreign keys, which catches joins that run but match
  unrelated columns. The model gets the problem and two more tries.
- An answer is limited to 300 tokens, because one can otherwise run on until the context is full.

### Filter by description

When the text in the filter field is two words or more and isn't a condition such as
`amount > 100`, Tablet offers to filter by it: "over 500 pages, cheapest first". The result is
ordinary filter tokens and a sort, which show what was understood and can be removed.

`FilterWriter` has the model fill in a form that can name only the table's columns. It asks for
conditions and the sort separately, and for a sort only when the phrase mentions one. It then drops
any value that's neither in the phrase nor in the table's first rows.

On iPhone the offer is a button over the rows. The system's suggestion list would cover the rows,
which filter as you type.

### Names and explanations

A query that still has the name it was made with, such as Query 3, gets a title from the model
when it's written or run. A name that someone chose never changes. Explain Query describes a
`SELECT` in a few sentences above the SQL, and says that it can be wrong.

### Privacy

Everything runs on the device. The prompts include a few values from the first 50 rows of each
table, so a model that runs anywhere else would need new privacy text and a new decision. When
Apple Intelligence isn't available, none of these controls appear.

## Alternatives

- **Private Cloud Compute.** Apple describes its model as far more capable. It needs an entitlement
  that Apple grants to App Store Small Business Program members, and works only in App Store,
  TestFlight and ad hoc builds. Planned once we have the entitlement, for writing queries only, and
  without values from the rows.
- **Suggesting a fix for a failed query.** Corrections were hit or miss.
- **A chat window.** The editor already shows the answer where it can be changed and run.

## Consequences

- Questions with a total over conditions, or an average for each group, are the likeliest to come
  out wrong.
- Phrases such as "youngest first" can sort the wrong way, and the model sometimes turns down a
  harmless request. Tablet tries once more, then says so.
- The words that mean an order ("first", "cheapest") and a missing value ("no", "without") are
  recognized in English only. In other languages, descriptions of filters give conditions but no
  sort.
- The scoring script isn't part of the repository. The scores can change when Apple updates the
  model.
