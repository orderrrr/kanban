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
/// The largest number in a ticket's or comment's ID (`TL-`, `C-`): 8 digits.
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
/// The longest comment, in characters after trimming.
pub const comment_chars_max: u32 = 2_000;
/// The most comments on the board, on every ticket together.
pub const comment_count_max: u32 = 10_000_000;
/// The most comments on one ticket itself. Its sub-tickets' comments are their
/// own; the ticket only shows them rolled up.
pub const ticket_comment_count_max: u32 = 10_000;
/// The comments on one page of a ticket's rolled-up comments.
pub const comment_page_comment_count: u32 = 50;
/// The most tickets, or comments, the two temporary whole-board reads give.
/// A bigger board is refused, so those reads cannot stall the server.
pub const whole_board_count_max: u32 = 10_000;

/// UTF-8 takes at most 4 bytes for one code point, so these hold any name,
/// description or comment within its limit.
pub const name_bytes_max: u32 = name_chars_max * 4;
pub const description_bytes_max: u32 = description_chars_max * 4;
pub const comment_bytes_max: u32 = comment_chars_max * 4;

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
    // Every comment can have its own number, and one ticket can hold the most
    // comments a ticket may have.
    std.debug.assert(comment_count_max <= generated_number_max);
    std.debug.assert(ticket_comment_count_max <= comment_count_max);
    std.debug.assert(comment_page_comment_count >= 1);
    std.debug.assert(comment_page_comment_count <= ticket_comment_count_max);
    // The whole-board reads serve boards no bigger than the board's limits.
    std.debug.assert(whole_board_count_max <= ticket_count_max);
    std.debug.assert(whole_board_count_max <= comment_count_max);
}
