//! The board's limits: every count and size the server holds itself to. The
//! design, section 4, gives the targets.

const std = @import("std");

/// The most tickets on the board, at every level together. Any one level may
/// hold all of them.
pub const ticket_count_max: u32 = 1_000_000;
/// The deepest a ticket nests: a top-level ticket is at depth 1.
pub const depth_max: u8 = 32;
/// The longest name, in characters (Unicode code points) after trimming.
pub const name_chars_max: u32 = 32;
/// The longest description, in characters after trimming.
pub const description_chars_max: u32 = 4_000;
/// The largest number in a ticket's, comment's or decision's ID (`TL-`, `C-`,
/// `D-`): 8 digits.
pub const generated_number_max: u32 = 99_999_999;
/// The longest position key, in bytes. A longer key means its column is
/// re-keyed instead.
pub const rank_bytes_max: u8 = 64;
/// The bytes of a count key: the keys at either end of a column, which count up
/// or down, and the evenly spaced keys of a re-keyed column. 4 digits of 62
/// give 14,776,336 keys, enough for every ticket on the board; one width serves
/// both, so a re-keyed column goes on counting at its ends.
pub const rank_even_bytes: u8 = 4;
/// The cards in one column on a level's first read. The design keeps it below
/// `column_page_card_count`, because that read carries four columns at once.
pub const level_page_card_count: u32 = 50;
/// The cards in one column on every read after the first.
pub const column_page_card_count: u32 = 100;
/// The most cards one read of a column's first cards gives (`first=`): 20
/// pages, about 400 KB, so a page that shows a deep column reads it again in
/// one request. A column shown further goes on with pages after a cursor.
pub const column_first_card_count_max: u32 = 2_000;
/// The longest comment, in characters after trimming.
pub const comment_chars_max: u32 = 2_000;
/// The most comments on the board, on every ticket together.
pub const comment_count_max: u32 = 10_000_000;
/// The most comments on one ticket itself. Its sub-tickets' comments are their
/// own; the ticket only shows them rolled up.
pub const ticket_comment_count_max: u32 = 10_000;
/// The comments on one page of a ticket's rolled-up comments.
pub const comment_page_comment_count: u32 = 50;
/// The longest question of a decision, in characters after trimming.
pub const question_chars_max: u32 = 500;
/// The longest label of a decision's option, in characters after trimming.
pub const option_label_chars_max: u32 = 100;
/// The longest one-line cost of a decision's option, in characters after
/// trimming.
pub const option_cost_chars_max: u32 = 200;
/// The longest "Other" answer to a decision, in characters after trimming.
pub const other_answer_chars_max: u32 = 2_000;
/// The longest note on a decided decision, in characters after trimming.
pub const decision_note_chars_max: u32 = 2_000;
/// The fewest options a decision offers: a question with one option is no
/// choice.
pub const decision_option_count_min: u8 = 2;
/// The most options a decision offers.
pub const decision_option_count_max: u8 = 6;
/// The most decisions on the board, on every ticket together.
pub const decision_count_max: u32 = 1_000_000;
/// The decisions on one page of a ticket's or the board's rolled-up
/// decisions. Fewer than a comment page holds: a decision, with its options,
/// "Other" answer and note in fixed buffers, is about 25 KB, and a page lives
/// in a request thread's fixed memory beside its buffers.
pub const decision_page_decision_count: u32 = 20;
/// The shortest search query, in characters after trimming. The search index
/// matches by three characters at a time, so a shorter query could only be
/// answered by reading every ticket.
pub const search_query_chars_min: u32 = 3;
/// The longest search query, in characters after trimming.
pub const search_query_chars_max: u32 = 100;
/// The most results one search gives, the best first.
pub const search_result_count_max: u32 = 50;
/// The longest snippet of a description or comment in a search result, in
/// characters.
pub const search_snippet_chars_max: u32 = 160;
/// The most index rows one search reads, over both passes (search rule 9).
/// A common part of a word, or a short word beside a common one, lets the
/// index propose most of the full board's 11 million rows, and the search
/// read them all, holding a request thread for up to a minute or two. Rows
/// are read at about 160,000 to 360,000 a second, so 100,000 rows cost about
/// 0.3 to 0.6 s of reading. The cap bounds the rows read, not FTS5's own work
/// inside a step, which merges the trigrams' lists before it gives a row: on
/// the full board a capped "commentary" still took 11 to 14 s under load,
/// against 72 s without the cap. The newest rows come first, so a capped
/// search misses only older matches (the operator, 01/12/2026).
pub const search_row_count_max: u32 = 100_000;
/// The longest one search runs, in milliseconds (search rule 10): it then
/// stops with the results it has. The cap above bounds the rows read, not
/// FTS5's own work inside a step, which took up to 21 s under load on the
/// full board, holding a request thread. A client waits 10 s for an answer
/// (the bench's, and the server's own socket timeout), so 5 s leaves a
/// stopped search time to answer within it (the operator, 01/12/2026).
pub const search_milliseconds_max: u32 = 5_000;

/// UTF-8 takes at most 4 bytes for one code point, so each of these holds
/// any text within its limit in characters.
pub const name_bytes_max: u32 = name_chars_max * 4;
pub const description_bytes_max: u32 = description_chars_max * 4;
pub const comment_bytes_max: u32 = comment_chars_max * 4;
pub const question_bytes_max: u32 = question_chars_max * 4;
pub const option_label_bytes_max: u32 = option_label_chars_max * 4;
pub const option_cost_bytes_max: u32 = option_cost_chars_max * 4;
pub const other_answer_bytes_max: u32 = other_answer_chars_max * 4;
pub const decision_note_bytes_max: u32 = decision_note_chars_max * 4;

comptime {
    // Every ticket can have its own number.
    std.debug.assert(ticket_count_max <= generated_number_max);
    // Re-keying gives every ticket of a full column its own even key...
    std.debug.assert(std.math.pow(u64, 62, rank_even_bytes) >= ticket_count_max);
    // ...and those keys are short enough to leave room for many inserts
    // between them before the next re-key.
    std.debug.assert(rank_bytes_max >= 2 * rank_even_bytes);
    std.debug.assert(level_page_card_count >= 1);
    std.debug.assert(level_page_card_count <= column_page_card_count);
    // The cap on a read of a column's first cards is a whole number of
    // pages, at least one, and never more than the board holds.
    std.debug.assert(column_first_card_count_max >= column_page_card_count);
    std.debug.assert(column_first_card_count_max % column_page_card_count == 0);
    std.debug.assert(column_first_card_count_max <= ticket_count_max);
    // Every comment can have its own number, and one ticket can hold the most
    // comments a ticket may have.
    std.debug.assert(comment_count_max <= generated_number_max);
    std.debug.assert(ticket_comment_count_max <= comment_count_max);
    std.debug.assert(comment_page_comment_count >= 1);
    std.debug.assert(comment_page_comment_count <= ticket_comment_count_max);
    // Every decision can have its own number, a page holds at least one, and
    // a decision offers a choice of at least two options.
    std.debug.assert(decision_count_max <= generated_number_max);
    std.debug.assert(decision_page_decision_count >= 1);
    std.debug.assert(decision_page_decision_count <= decision_count_max);
    std.debug.assert(decision_option_count_min >= 2);
    std.debug.assert(decision_option_count_min <= decision_option_count_max);
    // The shortest query is one trigram, the width of the search index's
    // tokens; the range of query lengths is not empty; and a search gives at
    // least one result.
    std.debug.assert(search_query_chars_min == 3);
    std.debug.assert(search_query_chars_min <= search_query_chars_max);
    std.debug.assert(search_result_count_max >= 1);
    // A snippet holds the longest query, so its match always shows whole.
    std.debug.assert(search_snippet_chars_max >= search_query_chars_max);
    // A search can read a full page's rows before it reaches the cap.
    std.debug.assert(search_row_count_max >= search_result_count_max);
}
