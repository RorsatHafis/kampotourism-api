-- Contact details and hand-picked related destinations. Additive only: existing rows keep working
-- (new columns are nullable or have defaults; no related rows means the automatic suggestion is used).

-- Language-neutral contact details, like content_item's address/contact_* columns.
alter table destination add column address       varchar(500);
alter table destination add column contact_phone varchar(80);
alter table destination add column contact_email varchar(254);
alter table destination add column website_url   varchar(1000);
alter table destination add column map_url       varchar(1000);
-- [{"platform": "facebook", "url": "https://..."}], in display order
alter table destination add column social_links  jsonb not null default '[]'::jsonb;

-- Ordered "related destinations" picked by an editor. Both ends are real destinations; a row disappears
-- automatically when either destination is deleted.
create table destination_related (
    destination_id          bigint  not null references destination (id) on delete cascade,
    related_destination_id  bigint  not null references destination (id) on delete cascade,
    position                integer not null,
    constraint pk_destination_related primary key (destination_id, related_destination_id),
    constraint uq_destination_related_position unique (destination_id, position),
    constraint chk_destination_related_not_self check (destination_id <> related_destination_id),
    constraint chk_destination_related_position check (position >= 0)
);

create index idx_destination_related_target on destination_related (related_destination_id);
