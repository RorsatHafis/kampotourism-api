package com.kampotourism.destination;

import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.Id;
import jakarta.persistence.IdClass;
import jakarta.persistence.Table;
import java.io.Serializable;
import java.util.Objects;

/** One hand-picked "related destination" link, in display order ({@code position} 0 comes first). */
@Entity
@Table(name = "destination_related")
@IdClass(DestinationRelation.Key.class)
public class DestinationRelation {

    @Id
    @Column(name = "destination_id")
    private Long destinationId;

    @Id
    @Column(name = "related_destination_id")
    private Long relatedDestinationId;

    @Column(nullable = false)
    private int position;

    protected DestinationRelation() {
    }

    DestinationRelation(Long destinationId, Long relatedDestinationId, int position) {
        this.destinationId = destinationId;
        this.relatedDestinationId = relatedDestinationId;
        this.position = position;
    }

    public Long getDestinationId() { return destinationId; }
    public Long getRelatedDestinationId() { return relatedDestinationId; }
    public int getPosition() { return position; }

    public static class Key implements Serializable {
        private Long destinationId;
        private Long relatedDestinationId;

        public Key() {
        }

        public Key(Long destinationId, Long relatedDestinationId) {
            this.destinationId = destinationId;
            this.relatedDestinationId = relatedDestinationId;
        }

        @Override
        public boolean equals(Object o) {
            return o instanceof Key k && Objects.equals(destinationId, k.destinationId)
                    && Objects.equals(relatedDestinationId, k.relatedDestinationId);
        }

        @Override
        public int hashCode() {
            return Objects.hash(destinationId, relatedDestinationId);
        }
    }
}
