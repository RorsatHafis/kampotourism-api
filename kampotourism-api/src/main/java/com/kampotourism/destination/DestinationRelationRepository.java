package com.kampotourism.destination;

import java.util.List;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Modifying;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;

public interface DestinationRelationRepository
        extends JpaRepository<DestinationRelation, DestinationRelation.Key> {

    List<DestinationRelation> findByDestinationIdOrderByPositionAsc(Long destinationId);

    /** Bulk delete, so a following insert of the same pairs/positions never clashes inside one flush. */
    @Modifying(flushAutomatically = true, clearAutomatically = true)
    @Query("delete from DestinationRelation r where r.destinationId = :destinationId")
    void deleteAllFor(@Param("destinationId") Long destinationId);
}
