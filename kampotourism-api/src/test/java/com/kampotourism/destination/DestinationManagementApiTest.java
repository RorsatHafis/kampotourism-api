package com.kampotourism.destination;

import static org.assertj.core.api.Assertions.assertThat;
import static org.hamcrest.Matchers.not;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import com.jayway.jsonpath.JsonPath;
import com.kampotourism.auth.AdminUser;
import com.kampotourism.auth.AdminUserRepository;
import com.kampotourism.auth.Role;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.ResultActions;
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;

/**
 * Destination management end to end: tag, practical facts, contact details and hand-picked related
 * destinations travel admin request -> database -> admin read -> public read. Requires Docker.
 * <p>
 * All tests share one database. To stay independent of each other and of their order, tests never put
 * contact details or hand-picked related destinations on the seeded destinations they don't restore, and
 * destinations they create use a sort order of 50 or more (after every seeded one), so the automatic
 * "first published destinations" choice stays bokor, riverside, salt-fields...
 */
@SpringBootTest
@AutoConfigureMockMvc
@Testcontainers
@ActiveProfiles("test")
class DestinationManagementApiTest {

    @Container
    @ServiceConnection
    static PostgreSQLContainer<?> postgres = new PostgreSQLContainer<>("postgres:16-alpine");

    @Autowired
    MockMvc mvc;

    @Autowired
    JdbcTemplate jdbc;

    @Autowired
    AdminUserRepository users;

    @Autowired
    PasswordEncoder passwords;

    // ------------------------------------------------------------------ migration

    @Test
    void migrationV7IsAppliedAndExistingDestinationsStayCompatible() throws Exception {
        assertThat(jdbc.queryForObject(
                "select success from flyway_schema_history where version = '7'", Boolean.class)).isTrue();
        assertThat(jdbc.queryForList("select column_name from information_schema.columns "
                + "where table_name = 'destination'", String.class))
                .contains("address", "contact_phone", "contact_email", "website_url", "map_url", "social_links");
        assertThat(jdbc.queryForObject("select count(*) from information_schema.tables "
                + "where table_name = 'destination_related'", Integer.class)).isEqualTo(1);
        // seeded rows got the defaults: no contact details, empty social links, no hand-picked related
        assertThat(jdbc.queryForObject("select count(*) from destination where slug in ('bokor', 'riverside', "
                + "'salt-fields', 'pepper-country', 'mangroves', 'river-sunrise') "
                + "and (social_links <> '[]'::jsonb or address is not null)", Integer.class)).isZero();

        String token = login();
        long bokor = idOf(token, "bokor");
        mvc.perform(get("/api/v1/admin/destinations/" + bokor).headers(auth(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.contact.socialLinks.length()").value(0))
                .andExpect(jsonPath("$.contact.address").doesNotExist())
                .andExpect(jsonPath("$.related.length()").value(0))
                .andExpect(jsonPath("$.translations.en.tag").value("Mountains & mist"))
                .andExpect(jsonPath("$.translations.en.distance").value("40 km from town"));
        mvc.perform(get("/api/v1/destinations/bokor"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.contact").doesNotExist())
                .andExpect(jsonPath("$.related.length()").value(2));
    }

    // ------------------------------------------------------------------ create -> read -> update -> read

    @Test
    void tagFactsAndContactAreSavedReturnedAndPublished() throws Exception {
        String token = login();
        long category = categoryId(token, "nature");

        // create
        String created = mvc.perform(post("/api/v1/admin/destinations").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("""
                                {"slug":"full-fields","categoryId":%d,"latitude":10.62,"longitude":104.02,
                                 "entranceFee":5,"entranceFeeCurrency":"USD","featured":false,"sortOrder":50,
                                 "contact":{"address":"Teuk Chhou, Kampot","phone":"+855 12 345 678",
                                   "email":"info@example.com","website":"https://example.com",
                                   "mapUrl":"https://maps.google.com/?q=10.62,104.02",
                                   "socialLinks":[{"platform":"facebook","url":"https://facebook.com/place"},
                                                  {"platform":"telegram","url":"https://t.me/place"}]},
                                 "translation":%s}
                                """.formatted(category, translation("Full Fields", "Rivers & rapids", "8 km from town"))))
                .andExpect(status().isCreated())
                .andExpect(jsonPath("$.translations.en.tag").value("Rivers & rapids"))
                .andExpect(jsonPath("$.translations.en.distance").value("8 km from town"))
                .andExpect(jsonPath("$.translations.en.openingHours").value("7:00–17:00"))
                .andExpect(jsonPath("$.contact.phone").value("+855 12 345 678"))
                .andExpect(jsonPath("$.contact.socialLinks[1].platform").value("telegram"))
                .andReturn().getResponse().getContentAsString();
        long id = ((Number) JsonPath.read(created, "$.id")).longValue();

        // read (admin)
        mvc.perform(get("/api/v1/admin/destinations/" + id).headers(auth(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.entranceFee").value(5))
                .andExpect(jsonPath("$.translations.en.duration").value("2–3 hours"))
                .andExpect(jsonPath("$.translations.en.bestFor").value("Swimmers"))
                .andExpect(jsonPath("$.translations.en.bring").value("Sandals"))
                .andExpect(jsonPath("$.translations.en.bestSeason").value("November–May"))
                .andExpect(jsonPath("$.translations.en.entranceFeeNote").value("Children free"))
                .andExpect(jsonPath("$.contact.address").value("Teuk Chhou, Kampot"))
                .andExpect(jsonPath("$.contact.email").value("info@example.com"))
                .andExpect(jsonPath("$.contact.website").value("https://example.com"))
                .andExpect(jsonPath("$.contact.mapUrl").value("https://maps.google.com/?q=10.62,104.02"))
                .andExpect(jsonPath("$.contact.socialLinks.length()").value(2));

        // public: tag, all facts (entrance fee from the destination-level amount + translated note) and contact
        mvc.perform(post("/api/v1/admin/destinations/" + id + "/publish").headers(auth(token)))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/destinations/full-fields"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.tag").value("Rivers & rapids"))
                .andExpect(jsonPath("$.facts.distance").value("8 km from town"))
                .andExpect(jsonPath("$.facts.duration").value("2–3 hours"))
                .andExpect(jsonPath("$.facts.bestFor").value("Swimmers"))
                .andExpect(jsonPath("$.facts.bring").value("Sandals"))
                .andExpect(jsonPath("$.facts.openingHours").value("7:00–17:00"))
                .andExpect(jsonPath("$.facts.bestSeason").value("November–May"))
                .andExpect(jsonPath("$.facts.entranceFee.amount").value(5))
                .andExpect(jsonPath("$.facts.entranceFee.currency").value("USD"))
                .andExpect(jsonPath("$.facts.entranceFee.note").value("Children free"))
                .andExpect(jsonPath("$.contact.address").value("Teuk Chhou, Kampot"))
                .andExpect(jsonPath("$.contact.phone").value("+855 12 345 678"))
                .andExpect(jsonPath("$.contact.socialLinks[0].url").value("https://facebook.com/place"));

        // update without "contact" (older clients) keeps the stored contact details
        long version = version(token, id);
        mvc.perform(put("/api/v1/admin/destinations/" + id).headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(update(category, version, null)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.contact.phone").value("+855 12 345 678"));

        // update with "contact" replaces it (fields left out are cleared)
        version = version(token, id);
        mvc.perform(put("/api/v1/admin/destinations/" + id).headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(update(category, version,
                                "{\"phone\":\"012 999 888\",\"socialLinks\":[{\"platform\":\"instagram\",\"url\":\"https://instagram.com/p\"}]}")))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.contact.phone").value("012 999 888"))
                .andExpect(jsonPath("$.contact.address").doesNotExist())
                .andExpect(jsonPath("$.contact.socialLinks.length()").value(1));

        // edit the English text: tag and facts change, blank optional facts are removed
        mvc.perform(put("/api/v1/admin/destinations/" + id + "/translations/en").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("""
                                {"name":"Full Fields","tag":"New label","summary":"S","lead":"L","description":["D"],
                                 "highlights":[],"tips":[],"distance":"9 km","duration":" ","bestFor":"Everyone"}
                                """))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.translations.en.tag").value("New label"))
                .andExpect(jsonPath("$.translations.en.duration").doesNotExist());

        // read again (admin and public)
        mvc.perform(get("/api/v1/admin/destinations/" + id).headers(auth(token)))
                .andExpect(jsonPath("$.translations.en.distance").value("9 km"))
                .andExpect(jsonPath("$.contact.email").doesNotExist())
                .andExpect(jsonPath("$.contact.socialLinks[0].platform").value("instagram"));
        mvc.perform(get("/api/v1/destinations/full-fields"))
                .andExpect(jsonPath("$.tag").value("New label"))
                .andExpect(jsonPath("$.facts.distance").value("9 km"))
                .andExpect(jsonPath("$.facts.bestFor").value("Everyone"))
                .andExpect(jsonPath("$.facts.duration").doesNotExist())
                .andExpect(jsonPath("$.contact.phone").value("012 999 888"))
                .andExpect(jsonPath("$.contact.address").doesNotExist());

        // a stale version is still refused
        mvc.perform(put("/api/v1/admin/destinations/" + id).headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON).content(update(category, 0, null)))
                .andExpect(status().isConflict());
    }

    @Test
    void factsAndTagAreTranslatedPerLanguage() throws Exception {
        String token = login();
        long id = idOf(token, "salt-fields");
        mvc.perform(put("/api/v1/admin/destinations/" + id + "/translations/km").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("""
                                {"name":"វាលអំបិល","tag":"ស្លាកខ្មែរ","summary":"S","lead":"L","description":["D"],
                                 "highlights":[],"tips":[],"distance":"៥ គ.ម","openingHours":"ពេញមួយថ្ងៃ"}
                                """))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.translations.km.tag").value("ស្លាកខ្មែរ"))
                .andExpect(jsonPath("$.translations.en.tag").exists());

        mvc.perform(get("/api/v1/destinations/salt-fields").param("lang", "km"))
                .andExpect(jsonPath("$.language").value("km"))
                .andExpect(jsonPath("$.tag").value("ស្លាកខ្មែរ"))
                .andExpect(jsonPath("$.facts.distance").value("៥ គ.ម"))
                .andExpect(jsonPath("$.facts.openingHours").value("ពេញមួយថ្ងៃ"));
        mvc.perform(get("/api/v1/destinations/salt-fields").param("lang", "en"))
                .andExpect(jsonPath("$.language").value("en"))
                .andExpect(jsonPath("$.tag").value(not("ស្លាកខ្មែរ")));

        mvc.perform(put("/api/v1/admin/destinations/" + id + "/translations/xx").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"name\":\"X\",\"summary\":\"S\",\"lead\":\"L\",\"description\":[],\"highlights\":[],\"tips\":[]}"))
                .andExpect(status().isBadRequest());
    }

    // ------------------------------------------------------------------ validation and authorization

    @Test
    void invalidContactDetailsAreRejectedFieldByField() throws Exception {
        String token = login();
        long category = categoryId(token, "nature");
        mvc.perform(post("/api/v1/admin/destinations").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("""
                                {"slug":"bad-contact","categoryId":%d,"sortOrder":1,
                                 "contact":{"phone":"call us","email":"not-an-email","website":"example.com",
                                   "mapUrl":"javascript:alert(1)",
                                   "socialLinks":[{"platform":"myspace","url":"ftp://x"}]},
                                 "translation":%s}
                                """.formatted(category, translation("Bad", "t", "1 km"))))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.errors['contact.phone']").exists())
                .andExpect(jsonPath("$.errors['contact.email']").exists())
                .andExpect(jsonPath("$.errors['contact.website']").value("must be an http(s) URL"))
                .andExpect(jsonPath("$.errors['contact.mapUrl']").value("must be an http(s) URL"))
                .andExpect(jsonPath("$.errors['contact.socialLinks[0].platform']").exists())
                .andExpect(jsonPath("$.errors['contact.socialLinks[0].url']").exists());

        mvc.perform(post("/api/v1/admin/destinations").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("""
                                {"slug":"dup-social","categoryId":%d,"sortOrder":1,
                                 "contact":{"socialLinks":[{"platform":"facebook","url":"https://facebook.com/a"},
                                                           {"platform":"other","url":"https://facebook.com/a"}]},
                                 "translation":%s}
                                """.formatted(category, translation("Dup", "t", "1 km"))))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.detail").value("Each social media link can only be added once."));
        // nothing was half-created
        assertThat(jdbc.queryForObject("select count(*) from destination where slug in ('bad-contact','dup-social')",
                Integer.class)).isZero();
    }

    @Test
    void destinationManagementRequiresAnEditorToken() throws Exception {
        mvc.perform(get("/api/v1/admin/destinations/1")).andExpect(status().isUnauthorized());
        mvc.perform(put("/api/v1/admin/destinations/1/related").contentType(MediaType.APPLICATION_JSON)
                .content("{\"destinationIds\":[]}")).andExpect(status().isUnauthorized());
        mvc.perform(put("/api/v1/admin/destinations/1/translations/en").contentType(MediaType.APPLICATION_JSON)
                .content("{}")).andExpect(status().isUnauthorized());
        mvc.perform(put("/api/v1/admin/destinations/1/related").header(HttpHeaders.AUTHORIZATION, "Bearer abc.def.ghi")
                .contentType(MediaType.APPLICATION_JSON).content("{\"destinationIds\":[]}"))
                .andExpect(status().isUnauthorized());
    }

    // ------------------------------------------------------------------ related destinations

    @Test
    void relatedDestinationsAreHandPickedOrderedValidatedAndFallBackToAutomatic() throws Exception {
        String token = login();
        long riverside = idOf(token, "riverside");
        long mangroves = idOf(token, "mangroves");
        long pepper = idOf(token, "pepper-country");
        long sunrise = idOf(token, "river-sunrise");

        // invalid lists are refused and change nothing
        related(token, riverside, List.of(riverside)).andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.detail").value("A destination cannot be related to itself."));
        related(token, riverside, List.of(mangroves, mangroves)).andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.detail").value("Each related destination can only be chosen once."));
        related(token, riverside, List.of(mangroves, 999_999L)).andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.detail").value("These destinations do not exist: [999999]"));
        related(token, riverside, List.of(1L, 3L, 4L, 5L, 6L)).andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.errors.destinationIds").exists());
        related(token, 999_999L, List.of(mangroves)).andExpect(status().isNotFound());
        mvc.perform(put("/api/v1/admin/destinations/" + riverside + "/related").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON).content("{}"))
                .andExpect(status().isBadRequest());
        assertThat(jdbc.queryForObject("select count(*) from destination_related where destination_id = ?",
                Integer.class, riverside)).isZero();

        // a valid list is stored in order and read back by the admin API
        related(token, riverside, List.of(mangroves, pepper, sunrise)).andExpect(status().isOk())
                .andExpect(jsonPath("$.related.length()").value(3))
                .andExpect(jsonPath("$.related[0].slug").value("mangroves"))
                .andExpect(jsonPath("$.related[1].slug").value("pepper-country"))
                .andExpect(jsonPath("$.related[2].slug").value("river-sunrise"))
                .andExpect(jsonPath("$.related[0].name").isNotEmpty())
                .andExpect(jsonPath("$.related[0].published").value(true));
        mvc.perform(get("/api/v1/admin/destinations/" + riverside).headers(auth(token)))
                .andExpect(jsonPath("$.related[0].id").value(mangroves))
                .andExpect(jsonPath("$.related[1].id").value(pepper))
                .andExpect(jsonPath("$.related[2].id").value(sunrise));

        // the public page shows them in that order; an unpublished one is skipped
        mvc.perform(post("/api/v1/admin/destinations/" + pepper + "/unpublish").headers(auth(token)))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/destinations/riverside"))
                .andExpect(jsonPath("$.related.length()").value(2))
                .andExpect(jsonPath("$.related[0].slug").value("mangroves"))
                .andExpect(jsonPath("$.related[1].slug").value("river-sunrise"));
        mvc.perform(get("/api/v1/admin/destinations/" + riverside).headers(auth(token)))
                .andExpect(jsonPath("$.related[1].published").value(false)); // the admin still sees it, marked
        mvc.perform(post("/api/v1/admin/destinations/" + pepper + "/publish").headers(auth(token)))
                .andExpect(status().isOk());

        // reordering replaces the list
        related(token, riverside, List.of(sunrise, mangroves)).andExpect(status().isOk())
                .andExpect(jsonPath("$.related[0].slug").value("river-sunrise"));
        mvc.perform(get("/api/v1/destinations/riverside"))
                .andExpect(jsonPath("$.related[0].slug").value("river-sunrise"))
                .andExpect(jsonPath("$.related[1].slug").value("mangroves"));

        // deleting a related destination removes the link (database cascade)
        long category = categoryId(token, "nature");
        String created = mvc.perform(post("/api/v1/admin/destinations").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"slug\":\"short-lived\",\"categoryId\":%d,\"sortOrder\":99,\"translation\":%s}"
                                .formatted(category, translation("Short", "t", "1 km"))))
                .andExpect(status().isCreated()).andReturn().getResponse().getContentAsString();
        long shortLived = ((Number) JsonPath.read(created, "$.id")).longValue();
        related(token, riverside, List.of(shortLived, mangroves)).andExpect(status().isOk());
        mvc.perform(delete("/api/v1/admin/destinations/" + shortLived).headers(auth(token)))
                .andExpect(status().isNoContent());
        mvc.perform(get("/api/v1/admin/destinations/" + riverside).headers(auth(token)))
                .andExpect(jsonPath("$.related.length()").value(1))
                .andExpect(jsonPath("$.related[0].slug").value("mangroves"));

        // an empty list goes back to the automatic choice (first published destinations, as before)
        related(token, riverside, List.of()).andExpect(status().isOk())
                .andExpect(jsonPath("$.related.length()").value(0));
        mvc.perform(get("/api/v1/destinations/riverside"))
                .andExpect(jsonPath("$.related.length()").value(2))
                .andExpect(jsonPath("$.related[0].slug").value("bokor"))
                .andExpect(jsonPath("$.related[1].slug").value("salt-fields"));
    }

    @Test
    void whenEveryHandPickedDestinationIsUnpublishedThePublicPageFallsBackToTheAutomaticChoice() throws Exception {
        String token = login();
        long owner = createDestination(token, "fallback-owner", 90);
        long draft = createDestination(token, "fallback-draft", 91);
        mvc.perform(post("/api/v1/admin/destinations/" + owner + "/publish").headers(auth(token)))
                .andExpect(status().isOk());

        // the only pick is a draft: visitors see the automatic choice, never the draft
        related(token, owner, List.of(draft)).andExpect(status().isOk())
                .andExpect(jsonPath("$.related[0].published").value(false));
        mvc.perform(get("/api/v1/destinations/fallback-owner"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.related.length()").value(2))
                .andExpect(jsonPath("$.related[0].slug").value("bokor"))
                .andExpect(jsonPath("$.related[1].slug").value("riverside"));

        // once the pick is published it replaces the automatic choice
        mvc.perform(post("/api/v1/admin/destinations/" + draft + "/publish").headers(auth(token)))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/destinations/fallback-owner"))
                .andExpect(jsonPath("$.related.length()").value(1))
                .andExpect(jsonPath("$.related[0].slug").value("fallback-draft"));
    }

    @Test
    void aRejectedRelatedListLeavesTheStoredListUnchanged() throws Exception {
        String token = login();
        long owner = createDestination(token, "keeps-its-list", 92);
        long bokor = idOf(token, "bokor");
        long riverside = idOf(token, "riverside");
        related(token, owner, List.of(riverside, bokor)).andExpect(status().isOk());

        related(token, owner, List.of(bokor, 999_999L)).andExpect(status().isBadRequest());
        related(token, owner, List.of(bokor, bokor)).andExpect(status().isBadRequest());
        related(token, owner, List.of(owner)).andExpect(status().isBadRequest());

        mvc.perform(get("/api/v1/admin/destinations/" + owner).headers(auth(token)))
                .andExpect(jsonPath("$.related.length()").value(2))
                .andExpect(jsonPath("$.related[0].id").value(riverside))
                .andExpect(jsonPath("$.related[1].id").value(bokor));
    }

    @Test
    void deletingADestinationAlsoRemovesItsOwnHandPickedLinks() throws Exception {
        String token = login();
        long owner = createDestination(token, "owner-to-delete", 93);
        long bokor = idOf(token, "bokor");
        related(token, owner, List.of(bokor, idOf(token, "riverside"))).andExpect(status().isOk());
        assertThat(jdbc.queryForObject("select count(*) from destination_related where destination_id = ?",
                Integer.class, owner)).isEqualTo(2);

        mvc.perform(delete("/api/v1/admin/destinations/" + owner).headers(auth(token)))
                .andExpect(status().isNoContent());

        assertThat(jdbc.queryForObject("select count(*) from destination_related where destination_id = ?",
                Integer.class, owner)).isZero();
        mvc.perform(get("/api/v1/admin/destinations/" + bokor).headers(auth(token)))
                .andExpect(status().isOk()); // the destinations it pointed to are untouched
    }

    @Test
    void anEditorCanManageDestinationsAndRelatedButNotAdminOnlySettings() throws Exception {
        String email = "editor-" + UUID.randomUUID() + "@test.local";
        String password = "editor-" + UUID.randomUUID();
        users.save(new AdminUser(email, passwords.encode(password), "Test editor", Role.EDITOR));
        String editor = login(email, password);

        long owner = createDestination(editor, "editor-made", 94);
        related(editor, owner, List.of(idOf(editor, "bokor"))).andExpect(status().isOk())
                .andExpect(jsonPath("$.related[0].slug").value("bokor"));
        mvc.perform(get("/api/v1/admin/destinations/" + owner).headers(auth(editor)))
                .andExpect(status().isOk());
        mvc.perform(get("/api/v1/admin/settings/homepage").headers(auth(editor)))
                .andExpect(status().isForbidden());
    }

    @Test
    void webAddressesUpToTheColumnLengthAreAcceptedAndLongerOnesRejectedPerField() throws Exception {
        String token = login();
        long category = categoryId(token, "nature");
        String longest = urlOfLength(1000);
        String tooLong = urlOfLength(1001);

        String created = mvc.perform(post("/api/v1/admin/destinations").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("""
                                {"slug":"long-links","categoryId":%d,"sortOrder":95,
                                 "contact":{"website":"%s","mapUrl":"%s",
                                   "socialLinks":[{"platform":"other","url":"%s"}]},
                                 "translation":%s}
                                """.formatted(category, longest, longest, longest, translation("Long", "t", "1 km"))))
                .andExpect(status().isCreated())
                .andReturn().getResponse().getContentAsString();
        assertThat((String) JsonPath.read(created, "$.contact.website")).hasSize(1000);
        assertThat((String) JsonPath.read(created, "$.contact.mapUrl")).hasSize(1000);

        // one character more is a validation error on the field (400), not a database error (409)
        mvc.perform(post("/api/v1/admin/destinations").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("""
                                {"slug":"too-long-links","categoryId":%d,"sortOrder":96,
                                 "contact":{"website":"%s","mapUrl":"%s",
                                   "socialLinks":[{"platform":"other","url":"%s"}]},
                                 "translation":%s}
                                """.formatted(category, tooLong, tooLong, tooLong, translation("Long", "t", "1 km"))))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.errors['contact.website']").exists())
                .andExpect(jsonPath("$.errors['contact.mapUrl']").exists())
                .andExpect(jsonPath("$.errors['contact.socialLinks[0].url']").exists());
        assertThat(jdbc.queryForObject("select count(*) from destination where slug = 'too-long-links'",
                Integer.class)).isZero();
    }

    // ------------------------------------------------------------------ OpenAPI

    @Test
    void openApiDocumentsTheRealDestinationSchemas() throws Exception {
        String docs = mvc.perform(get("/api-docs")).andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString();
        Map<String, Object> text = JsonPath.read(docs, "$.components.schemas.DestinationTranslationBody.properties");
        assertThat(text).containsKeys("name", "tag", "summary", "lead", "description", "highlights", "tips",
                "distance", "duration", "bestFor", "bring", "openingHours", "bestSeason", "entranceFeeNote");
        assertThat((String) JsonPath.read(docs,
                "$.paths['/api/v1/admin/destinations/{id}/translations/{lang}'].put.requestBody.content['application/json'].schema['$ref']"))
                .endsWith("/DestinationTranslationBody");
        assertThat((Map<String, Object>) JsonPath.read(docs, "$.components.schemas.CreateDestinationRequest.properties"))
                .containsKeys("contact", "translation");
        assertThat((Map<String, Object>) JsonPath.read(docs, "$.components.schemas.UpdateDestinationRequest.properties"))
                .containsKey("contact");
        assertThat((Map<String, Object>) JsonPath.read(docs, "$.components.schemas.AdminDestinationDetail.properties"))
                .containsKeys("contact", "related", "translations");
        assertThat((Map<String, Object>) JsonPath.read(docs, "$.components.schemas.DestinationContact.properties"))
                .containsKeys("address", "phone", "email", "website", "mapUrl", "socialLinks");
        assertThat((Map<String, Object>) JsonPath.read(docs, "$.components.schemas.DestinationDetail.properties"))
                .containsKeys("tag", "facts", "related", "contact");
        assertThat((String) JsonPath.read(docs,
                "$.paths['/api/v1/admin/destinations/{id}/related'].put.requestBody.content['application/json'].schema['$ref']"))
                .endsWith("/DestinationRelatedRequest");
        // the other modules keep their own shapes instead of overwriting each other
        assertThat((Map<String, Object>) JsonPath.read(docs, "$.components.schemas.TranslationBody.properties"))
                .containsKeys("title", "excerpt", "body");
        assertThat((Map<String, Object>) JsonPath.read(docs, "$.components.schemas.ItineraryTranslationBody.properties"))
                .containsKeys("title", "description");
        Map<String, Object> schemas = JsonPath.read(docs, "$.components.schemas");
        assertThat(schemas).containsKeys("ItineraryCreateRequest", "ItineraryUpdateRequest", "ItineraryImagesRequest",
                "ItineraryAdminDetail", "DestinationImagesRequest", "CreateRequest", "UpdateRequest", "ImagesRequest");
    }

    private ResultActions related(String token, long id, List<Long> ids) throws Exception {
        return mvc.perform(put("/api/v1/admin/destinations/" + id + "/related").headers(auth(token))
                .contentType(MediaType.APPLICATION_JSON)
                .content("{\"destinationIds\":" + ids + "}"));
    }

    // ------------------------------------------------------------------ helpers

    private static String translation(String name, String tag, String distance) {
        return """
                {"name":"%s","tag":"%s","summary":"A short summary","lead":"A longer lead.",
                 "description":["First paragraph"],"highlights":[{"title":"One","text":"Text"}],"tips":["A tip"],
                 "distance":"%s","duration":"2–3 hours","bestFor":"Swimmers","bring":"Sandals",
                 "openingHours":"7:00–17:00","bestSeason":"November–May","entranceFeeNote":"Children free"}
                """.formatted(name, tag, distance);
    }

    private static String update(long category, long version, String contactJson) {
        return """
                {"slug":"full-fields","categoryId":%d,"latitude":10.62,"longitude":104.02,"entranceFee":5,
                 "entranceFeeCurrency":"USD","featured":false,"sortOrder":50,%s"version":%d}
                """.formatted(category, contactJson == null ? "" : "\"contact\":" + contactJson + ",", version);
    }

    private long version(String token, long id) throws Exception {
        String body = mvc.perform(get("/api/v1/admin/destinations/" + id).headers(auth(token)))
                .andReturn().getResponse().getContentAsString();
        return ((Number) JsonPath.read(body, "$.version")).longValue();
    }

    private String login() throws Exception {
        return login("admin@test.local", "correct-horse-battery-staple");
    }

    private String login(String email, String password) throws Exception {
        String body = mvc.perform(post("/api/v1/auth/login").contentType(MediaType.APPLICATION_JSON)
                        .content("{\"email\":\"%s\",\"password\":\"%s\"}".formatted(email, password)))
                .andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString();
        return JsonPath.read(body, "$.accessToken");
    }

    /** A new draft destination (English text only) placed after every seeded one; returns its id. */
    private long createDestination(String token, String slug, int sortOrder) throws Exception {
        String body = mvc.perform(post("/api/v1/admin/destinations").headers(auth(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"slug\":\"%s\",\"categoryId\":%d,\"sortOrder\":%d,\"translation\":%s}"
                                .formatted(slug, categoryId(token, "nature"), sortOrder,
                                        translation(slug, "t", "1 km"))))
                .andExpect(status().isCreated()).andReturn().getResponse().getContentAsString();
        return ((Number) JsonPath.read(body, "$.id")).longValue();
    }

    /** An https address of exactly {@code length} characters. */
    private static String urlOfLength(int length) {
        String start = "https://example.com/";
        return start + "a".repeat(length - start.length());
    }

    private static HttpHeaders auth(String token) {
        HttpHeaders headers = new HttpHeaders();
        headers.setBearerAuth(token);
        return headers;
    }

    private long idOf(String token, String slug) throws Exception {
        String body = mvc.perform(get("/api/v1/admin/destinations").param("size", "100").headers(auth(token)))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        List<Number> ids = JsonPath.read(body, "$.items[?(@.slug=='" + slug + "')].id");
        return ids.get(0).longValue();
    }

    private long categoryId(String token, String slug) throws Exception {
        String body = mvc.perform(get("/api/v1/admin/categories").param("kind", "destination").headers(auth(token)))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        List<Number> ids = JsonPath.read(body, "$[?(@.slug=='" + slug + "')].id");
        return ids.get(0).longValue();
    }
}
