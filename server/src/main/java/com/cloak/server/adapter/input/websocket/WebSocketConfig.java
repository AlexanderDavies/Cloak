package com.cloak.server.adapter.input.websocket;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.socket.config.annotation.EnableWebSocket;
import org.springframework.web.socket.config.annotation.WebSocketConfigurer;
import org.springframework.web.socket.config.annotation.WebSocketHandlerRegistry;
import org.springframework.web.socket.server.standard.ServletServerContainerFactoryBean;

/**
 * Registers the inbound message handler at {@code /ws}. The HTTP upgrade is authenticated by the
 * resource-server filter chain (Task 2 {@code anyRequest().authenticated()}), so the negotiated
 * session's principal is the validated {@code JwtAuthenticationToken}.
 */
@Configuration
@EnableWebSocket
public class WebSocketConfig implements WebSocketConfigurer {

  /** The largest frame a client may send: 64 KB (slice3-message-envelope 1.4). */
  private static final int MAX_FRAME_LENGTH = 65_536;

  private final MessageWebSocketHandler handler;

  /**
   * Creates the configurer.
   *
   * @param handler the authenticated inbound message handler to register at {@code /ws}
   */
  public WebSocketConfig(MessageWebSocketHandler handler) {
    this.handler = handler;
  }

  @Override
  public void registerWebSocketHandlers(WebSocketHandlerRegistry registry) {
    registry.addHandler(handler, "/ws");
  }

  /**
   * Raises Tomcat's own limit of 8 KB, at which a text of a few thousand characters closes the
   * connection. Tomcat counts characters, not bytes: the same for the JSON and base64 that clients
   * send, which is ASCII. A larger frame closes the connection with code 1009. Tomcat allocates
   * this buffer for each connection, about 128 KB of heap even when it is idle.
   */
  @Bean
  ServletServerContainerFactoryBean webSocketContainer() {
    var container = new ServletServerContainerFactoryBean();
    container.setMaxTextMessageBufferSize(MAX_FRAME_LENGTH);
    return container;
  }
}
