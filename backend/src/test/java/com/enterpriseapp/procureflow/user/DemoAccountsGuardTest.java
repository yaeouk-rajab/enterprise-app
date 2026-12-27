package com.enterpriseapp.procureflow.user;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;

class DemoAccountsGuardTest {

  private final UserRepository users = mock(UserRepository.class);
  private final PasswordEncoder encoder = new BCryptPasswordEncoder(4);

  private User seeded(String email, String password) {
    User user = User.builder().email(email).passwordHash(encoder.encode(password)).build();
    when(users.findByEmailIgnoreCase(email)).thenReturn(Optional.of(user));
    return user;
  }

  @Test
  void deactivatesAccountsThatStillHaveThePublicPassword() {
    User admin = seeded(DemoAccountsGuard.ADMIN_EMAIL, DemoAccountsGuard.PUBLIC_PASSWORD);
    User manager = seeded("manager@procureflow.test", DemoAccountsGuard.PUBLIC_PASSWORD);

    new DemoAccountsGuard(users, encoder, "").run(null);

    assertThat(admin.isActive()).isFalse();
    assertThat(manager.isActive()).isFalse();
  }

  @Test
  void leavesAnAccountWithItsOwnPasswordAlone() {
    User manager = seeded("manager@procureflow.test", "a-password-someone-chose");

    new DemoAccountsGuard(users, encoder, "").run(null);

    assertThat(manager.isActive()).isTrue();
  }

  @Test
  void givesTheAdminTheBootstrapPasswordEvenAfterAnEarlierStartClosedIt() {
    User admin = seeded(DemoAccountsGuard.ADMIN_EMAIL, DemoAccountsGuard.PUBLIC_PASSWORD);
    admin.setActive(false);

    new DemoAccountsGuard(users, encoder, "a-long-bootstrap-password").run(null);

    assertThat(admin.isActive()).isTrue();
    assertThat(encoder.matches("a-long-bootstrap-password", admin.getPasswordHash())).isTrue();
  }

  @Test
  void refusesAWeakBootstrapPassword() {
    assertThatThrownBy(() -> new DemoAccountsGuard(users, encoder, "short"))
        .isInstanceOf(IllegalStateException.class);
    assertThatThrownBy(
            () -> new DemoAccountsGuard(users, encoder, DemoAccountsGuard.PUBLIC_PASSWORD))
        .isInstanceOf(IllegalStateException.class);
  }
}
