package com.cloak.server.adapter.input.websocket;

import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import org.springframework.stereotype.Component;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.handler.ConcurrentWebSocketSessionDecorator;

/**
 * Tracks open WebSocket sessions keyed by the connected user's Keycloak {@code sub}. Each is
 * wrapped once, on {@link #add}: receipts are sent from the inbound thread and deliveries from the
 * Kafka consumer, and a raw session fails when two threads write at once. Every outbound frame must
 * go to the wrapped session, by way of {@link SessionFrameSender}.
 */
@Component
public class WebSocketSessionRegistry {

  private static final int SEND_TIME_LIMIT_MILLIS = 10_000;
  private static final int BUFFER_SIZE_LIMIT_BYTES = 512 * 1024;

  // sub -> session id -> wrapped session
  private final ConcurrentHashMap<String, Map<String, WebSocketSession>> bySub =
      new ConcurrentHashMap<>();

  /**
   * Registers an open session for a connected user.
   *
   * @param sub the user's Keycloak {@code sub}
   * @param session the open session to track
   * @return the thread-safe session to send through
   */
  public WebSocketSession add(String sub, WebSocketSession session) {
    var safe =
        new ConcurrentWebSocketSessionDecorator(
            session, SEND_TIME_LIMIT_MILLIS, BUFFER_SIZE_LIMIT_BYTES);
    // compute, so a concurrent remove() cannot drop the entry this session is being put in.
    bySub.compute(
        sub,
        (key, sessions) -> {
          var updated =
              sessions == null ? new ConcurrentHashMap<String, WebSocketSession>() : sessions;
          updated.put(session.getId(), safe);
          return updated;
        });
    return safe;
  }

  /**
   * Drops a closed session for a user.
   *
   * @param sub the user's Keycloak {@code sub}
   * @param session the session to stop tracking, wrapped or not: it is matched by id
   */
  public void remove(String sub, WebSocketSession session) {
    // Drop the session and, atomically, the whole entry once it is empty — otherwise the map would
    // retain an empty entry for every sub that ever connected (an unbounded slow leak).
    bySub.computeIfPresent(
        sub,
        (key, sessions) -> {
          sessions.remove(session.getId());
          return sessions.isEmpty() ? null : sessions;
        });
  }

  /**
   * Returns one of a user's open sessions.
   *
   * @param sub the user's Keycloak {@code sub}
   * @param sessionId the id of the wanted session
   * @return the wrapped session, or empty if it is no longer registered
   */
  public Optional<WebSocketSession> find(String sub, String sessionId) {
    return Optional.ofNullable(bySub.getOrDefault(sub, Map.of()).get(sessionId));
  }

  /**
   * Returns the recipient's currently-open sessions.
   *
   * @param sub the recipient's Keycloak {@code sub}
   * @return the wrapped sessions, or an empty set if none
   */
  public Set<WebSocketSession> sessionsFor(String sub) {
    return Set.copyOf(bySub.getOrDefault(sub, Map.of()).values());
  }
}
