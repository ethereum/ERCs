"use strict";
// No interest at all: every local choice is uniform, the walker never speaks
// and nothing it reads changes what it does next. A walker with this plugin
// needs no model.

module.exports = function none() {
  return {
    name: "none",
    kind: "none",
    observe() {
      return {};
    },
    weigh() {
      return null;
    },
    speak() {
      return null;
    },
    mood() {
      return {};
    },
  };
};
