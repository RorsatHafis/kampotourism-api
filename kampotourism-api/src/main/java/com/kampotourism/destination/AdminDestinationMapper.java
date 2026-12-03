package com.kampotourism.destination;

import com.kampotourism.destination.AdminDestinationDtos.ContactBody;
import com.kampotourism.destination.AdminDestinationDtos.HighlightBody;
import com.kampotourism.destination.AdminDestinationDtos.SocialLinkBody;
import com.kampotourism.destination.AdminDestinationDtos.TranslationBody;
import java.util.List;

final class AdminDestinationMapper {

    private AdminDestinationMapper() {
    }

    static TranslationBody toBody(DestinationTranslation t) {
        List<HighlightBody> highlights = t.getHighlights().stream()
                .map(h -> new HighlightBody(h.title(), h.text()))
                .toList();
        return new TranslationBody(t.getName(), t.getTag(), t.getSummary(), t.getLead(), t.getDescription(),
                highlights, t.getTips(), t.getDistance(), t.getDuration(), t.getBestFor(), t.getBring(),
                t.getOpeningHours(), t.getBestSeason(), t.getEntranceFeeNote());
    }

    /** Trims text and turns blank optional fields into null so empty strings never reach the database. */
    static void apply(DestinationTranslation t, TranslationBody b) {
        t.edit(b.name().trim(), clean(b.tag()), b.summary().trim(), b.lead().trim(),
                b.description().stream().map(String::trim).toList(),
                b.highlights().stream().map(h -> new Highlight(h.title().trim(), h.text().trim())).toList(),
                b.tips().stream().map(String::trim).toList(),
                clean(b.distance()), clean(b.duration()), clean(b.bestFor()), clean(b.bring()),
                clean(b.openingHours()), clean(b.bestSeason()), clean(b.entranceFeeNote()));
    }

    static ContactBody toContact(Destination d) {
        List<SocialLinkBody> links = d.getSocialLinks().stream()
                .map(l -> new SocialLinkBody(l.platform(), l.url()))
                .toList();
        return new ContactBody(d.getAddress(), d.getContactPhone(), d.getContactEmail(), d.getWebsiteUrl(),
                d.getMapUrl(), links);
    }

    /** Stores the contact details; {@code null} clears them all. Links must already be validated. */
    static void applyContact(Destination d, ContactBody c) {
        if (c == null) {
            d.editContact(null, null, null, null, null, List.of());
            return;
        }
        d.editContact(clean(c.address()), clean(c.phone()), clean(c.email()), clean(c.website()), clean(c.mapUrl()),
                socialLinks(c));
    }

    static List<SocialLink> socialLinks(ContactBody c) {
        if (c == null || c.socialLinks() == null) {
            return List.of();
        }
        return c.socialLinks().stream()
                .map(l -> new SocialLink(l.platform().trim(), l.url().trim()))
                .toList();
    }

    private static String clean(String value) {
        return (value == null || value.isBlank()) ? null : value.trim();
    }
}
