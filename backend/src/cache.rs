//! In-memory cache (Moka) for master data that every form needs and that
//! rarely changes: accounts, contacts, products, taxes, settings.
//!
//! Invalidation is by *tag generation*. Each cached entry's key embeds the
//! current generation of the tags it depends on; bumping a tag makes every
//! such key unreachable at once (O(1), no scan) and Moka evicts the orphans
//! by TTL and size. Tags are bumped by this API's own writes and by the
//! database webhook, so a change made anywhere shows up immediately.
//! Figures (balances, reports, documents) are never cached.

use std::{
    sync::atomic::{AtomicU64, Ordering},
    time::Duration,
};

use bytes::Bytes;
use moka::future::Cache;

/// Upper bound of cached JSON, in bytes (64 MiB), whatever the number of entries.
const MAX_CACHE_BYTES: u64 = 64 * 1024 * 1024;

/// A family of master data a cached result depends on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tag {
    /// Chart of accounts.
    Accounts,

    /// Customers, suppliers and other contacts.
    Contacts,

    /// Products and bundle recipes.
    Products,

    /// Tax rates.
    Taxes,

    /// Company settings, including the period lock.
    Settings,

    /// Account roles used by automatic postings.
    Links,

    /// Sales channel configuration.
    Channels,

    /// Finance users and their roles.
    Members,
}

impl Tag {
    /// Every tag, for a full flush.
    pub const ALL: [Tag; 8] = [
        Tag::Accounts,
        Tag::Contacts,
        Tag::Products,
        Tag::Taxes,
        Tag::Settings,
        Tag::Links,
        Tag::Channels,
        Tag::Members,
    ];

    /// Tags affected when a row of a table changes (used by the database webhook).
    ///
    /// # Arguments
    ///
    /// * `table` - Table name as the webhook reports it, without schema.
    ///
    /// # Returns
    ///
    /// The tags to bump; empty for tables no cached result depends on.
    pub fn for_table(table: &str) -> &'static [Tag] {
        match table {
            "fin_accounts" => &[Tag::Accounts, Tag::Links],
            "fin_account_links" => &[Tag::Links],
            "fin_contacts" => &[Tag::Contacts],
            "fin_products" | "fin_product_components" => &[Tag::Products],
            "fin_taxes" => &[Tag::Taxes],
            "fin_settings" => &[Tag::Settings, Tag::Members],
            "fin_channels" => &[Tag::Channels],
            "fin_members" => &[Tag::Members],
            _ => &[],
        }
    }
}

/// Cached operation results plus the generation counter of every tag.
pub struct DataCache {
    /// Result JSON by key. Keys embed tag generations (see [`DataCache::key`]).
    entries: Cache<String, Bytes>,

    /// Current generation per tag, indexed by the tag's discriminant.
    generations: [AtomicU64; 8],
}

impl DataCache {
    /// Creates an empty cache.
    ///
    /// # Arguments
    ///
    /// * `ttl` - How long an entry may be served before it is fetched again.
    ///
    /// # Returns
    ///
    /// The cache, bounded to [`MAX_CACHE_BYTES`] of JSON.
    pub fn new(ttl: Duration) -> Self {
        Self {
            entries: Cache::builder()
                .weigher(|key: &String, value: &Bytes| u32::try_from(key.len() + value.len()).unwrap_or(u32::MAX))
                .max_capacity(MAX_CACHE_BYTES)
                .time_to_live(ttl)
                .build(),
            generations: Default::default(),
        }
    }

    /// Current generation of a tag.
    ///
    /// # Arguments
    ///
    /// * `tag` - The tag to read.
    ///
    /// # Returns
    ///
    /// How many times the tag has been invalidated since start-up.
    fn generation(&self, tag: Tag) -> u64 {
        self.generations[tag as usize].load(Ordering::Relaxed)
    }

    /// Builds the cache key of an operation result, valid only for the tags' current generations.
    ///
    /// # Arguments
    ///
    /// * `op` - Operation name.
    /// * `args` - Canonical JSON text of the arguments.
    /// * `tags` - Tags the result depends on.
    ///
    /// # Returns
    ///
    /// A key that changes as soon as any of `tags` is invalidated.
    pub fn key(&self, op: &str, args: &str, tags: &[Tag]) -> String {
        let mut key = String::with_capacity(op.len() + args.len() + tags.len() * 6 + 2);
        key.push_str(op);
        for tag in tags {
            key.push('|');
            key.push_str(&self.generation(*tag).to_string());
        }
        key.push('|');
        key.push_str(args);
        key
    }

    /// Looks up a cached result.
    ///
    /// # Arguments
    ///
    /// * `key` - Key from [`DataCache::key`].
    ///
    /// # Returns
    ///
    /// The cached JSON, or `None` when absent, expired or invalidated.
    pub async fn get(&self, key: &str) -> Option<Bytes> {
        self.entries.get(key).await
    }

    /// Stores a result.
    ///
    /// # Arguments
    ///
    /// * `key` - Key from [`DataCache::key`], computed *before* the query ran.
    /// * `value` - Result JSON.
    pub async fn put(&self, key: String, value: Bytes) {
        self.entries.insert(key, value).await;
    }

    /// Makes every entry that depends on any of the tags unreachable.
    ///
    /// # Arguments
    ///
    /// * `tags` - Tags whose data changed.
    pub fn invalidate(&self, tags: &[Tag]) {
        for tag in tags {
            self.generations[*tag as usize].fetch_add(1, Ordering::Relaxed);
        }
    }

    /// Number of entries currently held, including not-yet-evicted orphans.
    ///
    /// # Returns
    ///
    /// Moka's (eventually consistent) entry count.
    pub fn entry_count(&self) -> u64 {
        self.entries.entry_count()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Bumping one tag hides the entries built on it and leaves the others servable.
    #[tokio::test]
    async fn a_tag_bump_orphans_only_the_entries_that_depend_on_it() {
        let cache = DataCache::new(Duration::from_secs(60));
        let accounts = cache.key("accounts.options", "{}", &[Tag::Accounts]);
        let taxes = cache.key("taxes.list", "{}", &[Tag::Taxes]);
        cache.put(accounts.clone(), Bytes::from_static(b"[1]")).await;
        cache.put(taxes.clone(), Bytes::from_static(b"[2]")).await;

        cache.invalidate(&[Tag::Accounts]);

        let accounts_now = cache.key("accounts.options", "{}", &[Tag::Accounts]);
        assert_ne!(accounts_now, accounts);
        assert!(cache.get(&accounts_now).await.is_none());
        assert_eq!(cache.key("taxes.list", "{}", &[Tag::Taxes]), taxes);
        assert_eq!(cache.get(&taxes).await.as_deref(), Some(&b"[2]"[..]));
    }

    /// A result stored under a key computed before a concurrent write is never served afterwards.
    #[tokio::test]
    async fn a_result_read_before_a_write_cannot_be_served_after_it() {
        let cache = DataCache::new(Duration::from_secs(60));
        let key_before_write = cache.key("contacts.options", "{}", &[Tag::Contacts]);
        cache.invalidate(&[Tag::Contacts]);
        cache.put(key_before_write, Bytes::from_static(b"stale")).await;

        let key_now = cache.key("contacts.options", "{}", &[Tag::Contacts]);
        assert!(cache.get(&key_now).await.is_none());
    }

    /// Two calls with different arguments must not collide on one entry.
    #[test]
    fn different_arguments_never_share_an_entry() {
        let cache = DataCache::new(Duration::from_secs(60));
        assert_ne!(
            cache.key("contacts.options", r#"{"kind":"customer"}"#, &[Tag::Contacts]),
            cache.key("contacts.options", r#"{"kind":"supplier"}"#, &[Tag::Contacts]),
        );
    }

    /// The webhook's table names map to the tags whose cached data they feed.
    #[test]
    fn the_webhook_maps_tables_to_the_right_tags() {
        assert_eq!(Tag::for_table("fin_accounts"), &[Tag::Accounts, Tag::Links]);
        assert_eq!(Tag::for_table("fin_products"), &[Tag::Products]);
        assert!(Tag::for_table("orders").is_empty());
    }
}
