import { Component, html } from "../app/preact.mjs";
import { edgeNote, ROUTE_NAME, StackTopology } from "../network/topology.mjs";

export class Topology extends Component {
  constructor(props) {
    super(props);
    this.state = { selected: null };
  }
  render({ state }, { selected }) {
    const topology = state?.topology;
    const shown = (id) => state?.overview?.tari_enabled || id !== "tari";
    const nodes = (topology?.nodes || []).filter((node) => shown(node.id));
    const edges = (topology?.edges || []).filter((edge) => shown(edge.from) && shown(edge.to));
    const name = (id) =>
      id === "internet" ? "the internet" : nodes.find((node) => node.id === id)?.label || id;
    const connection = (edge) =>
      html`<li>${name(edge.from)} → ${name(edge.to)}: ${ROUTE_NAME[edge.leak ? "clearnet" : edge.route] || "Unverified"} · ${edge.label}${edgeNote(edge)}</li>`;
    const node = nodes.find((entry) => entry.id === selected);
    return html`<section class="panel" aria-label="Configured topology">
      <h4>Configured topology</h4>
      <p>These are configured paths, not observed traffic or proof of reachability. RPC, ZMQ and gRPC reachability is not measured here.</p>
      ${
        topology
          ? html`<${StackTopology} topology=${{ nodes, edges }} />
      <ul>${edges.filter((edge) => edge.kind !== "internal" && edge.route !== "inactive").map(connection)}</ul>
      <div class="topology-nodes">${nodes
        .filter(({ internal }) => !internal)
        .map(
          ({ id, label }) =>
            html`<button type="button" aria-pressed=${id === selected} onClick=${() => this.setState({ selected: id })}>${label || id}</button>`,
        )}</div>`
          : html`<p>Topology not reported.</p>`
      }
      ${
        node
          ? html`<section aria-label="Service inspector"><h5>${node.label || node.id}</h5>
        <p>${node.remote === true ? "Remote node" : node.remote === false ? "Local node" : "Configured component"}</p>
        <ul>${edges.filter((edge) => edge.route !== "inactive" && (edge.from === node.id || edge.to === node.id)).map(connection)}</ul>
        <a href="?page=settings&advanced=node-and-network">Node and network settings</a></section>`
          : null
      }
    </section>`;
  }
}
